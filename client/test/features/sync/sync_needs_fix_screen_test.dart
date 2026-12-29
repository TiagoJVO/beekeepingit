import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/validation/sync_op_validator.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_needs_fix_screen.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/bottom_chrome.dart';

/// Widget tests for the needs-fix list (EPIC-06 #7, D-12 notify-and-fix): the
/// rejected offline writes retained in the local dead-letter, rendered so the
/// user can fix (deep-link to edit) or dismiss them. Driven through the real
/// [SyncRejectedRepository] over an in-memory [LocalStoreEngine] fake, so the
/// watch/delete round-trip (a Dismiss actually removing the row live) is
/// exercised, not just the initial render.
void main() {
  // #639 (FR-UX-2, FR-AX-1): this route is declared OUTSIDE the app shell, so
  // it carries neither bottom navigation nor the desktop rail — its own app
  // bar is the only way out. The `leading` was already here; the accessible
  // name on it was not, so an icon-only control announced nothing to a screen
  // reader.
  //
  // Unlike the organization-details and stock-declaration harnesses (plain
  // `MaterialApp(home:)`, so they can only pin presence + a11y label),
  // [_harness] already wires a GoRouter that declares `/account` for the "Fix"
  // navigation — so the landing is pinned here too. The live-router sweep in
  // test/routing/pushed_screen_exit_test.dart pins it against the REAL router;
  // this one pins it against the stub, which is what keeps this file readable
  // on its own.
  group('the app bar offers a way back (#639, FR-UX-2)', () {
    testWidgets('the app bar has a back button', (tester) async {
      await tester.pumpWidget(_harness(_FakeRejectedStore([])));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('needs-fix-back-button')), findsOneWidget);
    });

    testWidgets('the back button has a tooltip/semantic label', (tester) async {
      await tester.pumpWidget(_harness(_FakeRejectedStore([])));
      await tester.pumpAndSettle();

      final button = tester.widget<IconButton>(
        find.byKey(const Key('needs-fix-back-button')),
      );
      expect(button.tooltip, isNotNull);
      expect(button.tooltip, isNotEmpty);
    });

    testWidgets('tapping it leaves for /account', (tester) async {
      await tester.pumpWidget(_harness(_FakeRejectedStore([])));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-back-button')));
      await tester.pumpAndSettle();

      // The stub `/account` route renders this text and nothing else does, so
      // finding it means the router actually left `/sync-needs-fix`.
      expect(find.text('account'), findsOneWidget);
      expect(find.byKey(const Key('needs-fix-back-button')), findsNothing);
    });
  });

  testWidgets('Try again also re-runs the badge count, which keeps the '
      'default retry (#1077)', (tester) async {
    expect(syncNeedsFixCountProvider.retry, isNull);
    var counts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          memberNamesProvider.overrideWith((ref) async => <String, String>{}),
          syncRejectedRepositoryProvider.overrideWith(
            (ref) => SyncRejectedRepository(_FakeRejectedStore([])),
          ),
          syncRejectedOpsProvider.overrideWith(
            (ref) => Stream.error(StateError('boom')),
          ),
          syncNeedsFixCountProvider.overrideWith((ref) {
            counts++;
            return Stream.error(StateError('boom'));
          }),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: SyncNeedsFixScreen(),
        ),
      ),
    );
    // The header badge is what listens to it in the app.
    ProviderScope.containerOf(tester.element(find.byType(SyncNeedsFixScreen)))
        .listen(syncNeedsFixCountProvider, (_, _) {});
    await tester.pumpAndSettle();
    expect(counts, 1);

    await tester.tap(find.byKey(const Key('load-error-retry')));
    await tester.pumpAndSettle();

    expect(counts, 2);
  });

  group('edits of records the server does not have (#990)', () {
    const gone =
        'This record is no longer on the server, so your change was not saved.';
    const deleted = 'This record was deleted, so your change was not saved.';

    Map<String, Object?> goneRow({
      String id = 'r1',
      String code = 'not_found',
      String entityType = 'apiary',
      Map<String, Object?> data = const {
        'name': 'Serra Norte',
        'notes': 'by the dam',
        'location_lon': -8.6,
        'location_lat': 41.1,
      },
      bool whole = true,
    }) => _row(
      id: id,
      entityType: entityType,
      payload: jsonEncode({
        'op': 'patch',
        'entity_type': entityType,
        'id': '33333333-3333-4333-8333-333333333333',
        'data': data,
        if (whole) 'whole_record': true,
      }),
      errorDetail: '{"errors":[{"field":"id","code":"$code"}]}',
    );

    Future<void> pump(
      WidgetTester tester,
      _FakeRejectedStore store, {
      Locale? locale,
    }) async {
      await tester.pumpWidget(_harness(store, locale: locale));
      await tester.pumpAndSettle();
    }

    final createAgain = find.byKey(const Key('needs-fix-create-again-r1'));
    final fix = find.byKey(const Key('needs-fix-fix-r1'));
    final dismiss = find.byKey(const Key('needs-fix-dismiss-r1'));

    testWidgets('shows what was kept, with Create again and Dismiss only', (
      tester,
    ) async {
      await pump(tester, _FakeRejectedStore([goneRow()]));

      expect(find.text(gone), findsOneWidget);
      expect(find.textContaining('Name: Serra Norte'), findsOneWidget);
      expect(find.textContaining('Notes: by the dam'), findsOneWidget);
      expect(createAgain, findsOneWidget);
      expect(dismiss, findsOneWidget);
      expect(fix, findsNothing);
    });

    testWidgets('a deleted record has its own text', (tester) async {
      await pump(tester, _FakeRejectedStore([goneRow(code: 'deleted')]));

      expect(find.text(deleted), findsOneWidget);
      expect(createAgain, findsOneWidget);
      expect(fix, findsNothing);
    });

    testWidgets('speaks Portuguese', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([goneRow()]),
        locale: const Locale('pt'),
      );

      expect(
        find.text(
          'Este registo já não existe no servidor, por isso a alteração não foi guardada.',
        ),
        findsOneWidget,
      );
      expect(find.text('Criar de novo'), findsOneWidget);
    });

    testWidgets('Create again writes the record back and drops the entry', (
      tester,
    ) async {
      final store = _FakeRejectedStore([goneRow()]);
      await pump(tester, store);

      await tester.tap(createAgain);
      await tester.pumpAndSettle();

      expect(
        store.inserts.single.$1,
        contains('INSERT OR REPLACE INTO apiaries'),
      );
      expect(
        store.inserts.single.$2,
        containsAll([
          '33333333-3333-4333-8333-333333333333',
          'Serra Norte',
          'by the dam',
        ]),
      );
      expect(store.rows, isEmpty);
    });

    testWidgets('Dismiss asks first: it is the only copy', (tester) async {
      final store = _FakeRejectedStore([goneRow()]);
      await pump(tester, store);

      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('needs-fix-dismiss-cancel')));
      await tester.pumpAndSettle();
      expect(store.rows, hasLength(1));

      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('needs-fix-dismiss-confirm')));
      await tester.pumpAndSettle();
      expect(store.rows, isEmpty);
    });

    testWidgets('an entry an older app kept (changed columns only) shows its '
        'values without Create again', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          goneRow(
            entityType: 'todo',
            data: {'title': 'Feed', 'priority': 'low'},
            whole: false,
          ),
        ]),
      );

      expect(find.textContaining('Title: Feed'), findsOneWidget);
      expect(createAgain, findsNothing);
      expect(dismiss, findsOneWidget);
      expect(fix, findsNothing);
    });

    testWidgets('a kept record missing a required field offers Dismiss only', (
      tester,
    ) async {
      await pump(
        tester,
        _FakeRejectedStore([
          goneRow(data: {'notes': 'by the dam'}),
        ]),
      );

      expect(find.textContaining('Notes: by the dam'), findsOneWidget);
      expect(createAgain, findsNothing);
    });

    testWidgets('a kept activity shows its own values', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          goneRow(
            entityType: 'activity',
            data: {
              'apiary_id': '11111111-1111-4111-8111-111111111111',
              'type': 'harvest',
              'occurred_at': '2026-07-14',
              'attributes': {'honey_kg': 4},
            },
          ),
        ]),
      );

      expect(find.textContaining(': 4'), findsOneWidget);
      expect(find.textContaining('honey_kg'), findsNothing);
      expect(createAgain, findsOneWidget);
    });

    for (final (field, label) in [
      ('apiary_id', 'Apiary'),
      ('journey_id', 'Journey'),
    ]) {
      testWidgets('a $field not_found keeps its own text and Fix', (
        tester,
      ) async {
        await pump(
          tester,
          _FakeRejectedStore([
            _row(
              id: 'r1',
              entityType: 'activity',
              payload: '{"data":{"apiary_id":"apiary-7"}}',
              errorDetail:
                  '{"errors":[{"field":"data.$field","code":"not_found"}]}',
            ),
          ]),
        );

        expect(
          find.text(
            '$label: this no longer exists, or you no longer have access to it.',
          ),
          findsOneWidget,
        );
        expect(fix, findsOneWidget);
        expect(createAgain, findsNothing);
      });
    }

    testWidgets('a counter of a deleted apiary has nothing to fix', (
      tester,
    ) async {
      await pump(
        tester,
        _FakeRejectedStore([
          _row(
            id: 'r1',
            errorDetail:
                '{"errors":[{"field":"data.apiary_id","code":"deleted"}]}',
          ),
        ]),
      );

      expect(find.text('The apiary was deleted.'), findsOneWidget);
      expect(fix, findsNothing);
    });

    testWidgets('shows every labelled column it kept', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          goneRow(
            entityType: 'todo',
            data: {
              'title': 'Feed',
              'priority': 'high',
              'status': 'done',
              'apiary_id': 'a1',
              'assignee_id': 'u1',
            },
          ),
        ]),
      );

      for (final line in [
        'Title: Feed',
        'Priority: ',
        'Status: ',
        'Apiary: ',
        'Assignee: ',
      ]) {
        expect(find.textContaining(line), findsOneWidget, reason: line);
      }
      expect(find.textContaining('u1'), findsNothing);
      expect(find.textContaining('a1'), findsNothing);
    });

    testWidgets('one reading stop holds the kept values', (tester) async {
      await pump(tester, _FakeRejectedStore([goneRow()]));

      final kept = find.textContaining('Name: Serra Norte');
      expect(
        tester
            .widget<SelectableText>(
              find.ancestor(of: kept, matching: find.byType(SelectableText)),
            )
            .data,
        contains('Notes: by the dam'),
      );
    });

    testWidgets('a location, and journey defaults, are shown too', (
      tester,
    ) async {
      await pump(
        tester,
        _FakeRejectedStore([
          goneRow(),
          goneRow(
            id: 'r2',
            entityType: 'journey',
            data: {
              'name': 'Spring',
              'main_activity_type': 'harvest',
              'default_attributes': {'honey_kg': 7},
            },
          ),
        ]),
      );

      expect(find.textContaining('41.1'), findsOneWidget);
      expect(find.textContaining(': 7'), findsOneWidget);
    });

    testWidgets('says what Create again does not bring back, and the hive '
        'count it does', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          {
            ...goneRow(),
            'payload': jsonEncode({
              'id': '33333333-3333-4333-8333-333333333333',
              'data': {
                'name': 'Serra',
                'location_lon': 1.0,
                'location_lat': 2.0,
              },
              'whole_record': true,
              'counters': [
                {'id': 'c1', 'counter_type': 'hive', 'value': 12},
              ],
            }),
          },
        ]),
      );

      expect(find.textContaining('12'), findsOneWidget);
      expect(
        find.text('Activities, todos and journey plans are not created again.'),
        findsOneWidget,
      );
    });

    testWidgets('confirms after Create again', (tester) async {
      await pump(tester, _FakeRejectedStore([goneRow()]));

      await tester.tap(createAgain);
      await tester.pumpAndSettle();

      expect(find.text('Created again.'), findsOneWidget);
    });

    testWidgets('Dismiss of an ordinary refused edit asks too', (tester) async {
      await pump(tester, _FakeRejectedStore([_row(id: 'r1')]));

      await tester.tap(dismiss);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('needs-fix-dismiss-confirm')),
        findsOneWidget,
      );
    });

    testWidgets('Dismiss of a refused delete does not ask', (tester) async {
      final store = _FakeRejectedStore([
        {..._row(id: 'r1'), 'op': 'delete'},
      ]);
      await pump(tester, store);

      await tester.tap(dismiss);
      await tester.pumpAndSettle();

      expect(store.rows, isEmpty);
    });

    testWidgets('a deleted parent is named in a whole sentence, in Portuguese '
        'with its gender', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          _row(
            id: 'r1',
            errorDetail:
                '{"errors":[{"field":"data.apiary_id","code":"deleted"}]}',
          ),
          _row(
            id: 'r2',
            entityType: 'journey_plan_item',
            errorDetail:
                '{"errors":[{"field":"data.journey_id","code":"deleted"}]}',
          ),
        ]),
        locale: const Locale('pt'),
      );

      expect(find.text('O apiário foi eliminado.'), findsOneWidget);
      expect(find.text('A jornada foi eliminada.'), findsOneWidget);
    });

    testWidgets('a child of a refused create says to fix the parent first, '
        'and Fix leads there', (tester) async {
      await pump(
        tester,
        _FakeRejectedStore([
          {
            ...goneRow(id: 'parent', whole: false),
            'op': 'put',
            'fix_apiary_id': 'apiary-1',
            'error_detail': '{"errors":[]}',
          },
          _row(
            id: 'r1',
            errorDetail:
                '{"errors":[{"field":"data.apiary_id","code":"not_found"}]}',
          ),
        ]),
      );

      expect(
        find.text('Fix the apiary first: it has not been saved yet.'),
        findsOneWidget,
      );
      await tester.tap(fix);
      await tester.pumpAndSettle();
      expect(find.text('edit apiary-1'), findsOneWidget);
    });

    testWidgets('the same for a plan item of a refused journey', (
      tester,
    ) async {
      await pump(
        tester,
        _FakeRejectedStore([
          {
            ..._row(
              id: 'parent',
              entityType: 'journey',
              fixApiaryId: 'j1',
              errorDetail: '{"errors":[]}',
            ),
            'op': 'put',
          },
          _row(
            id: 'r1',
            entityType: 'journey_plan_item',
            payload: '{"data":{"journey_id":"j1"}}',
            errorDetail:
                '{"errors":[{"field":"data.journey_id","code":"not_found"}]}',
          ),
        ]),
      );

      expect(
        find.text('Fix the journey first: it has not been saved yet.'),
        findsOneWidget,
      );
      await tester.ensureVisible(fix);
      await tester.tap(fix);
      await tester.pumpAndSettle();
      expect(find.text('edit journey j1'), findsOneWidget);
    });
  });

  testWidgets('empty state when there is nothing to fix', (tester) async {
    await tester.pumpWidget(_harness(_FakeRejectedStore([])));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('needs-fix-empty')), findsOneWidget);
  });

  testWidgets(
    'renders one card per rejected op, with a localized non-technical message '
    "(never the server's raw validation text) (#426)",
    (tester) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1'), // an apiary_counter rejection (default)
        _row(id: 'r2', entityType: 'apiary'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('needs-fix-r1')), findsOneWidget);
      expect(find.byKey(const Key('needs-fix-r2')), findsOneWidget);
      // The server's raw field-level message is NOT surfaced — a localized,
      // non-technical message is shown instead (#426), now mapped from the
      // rejection's (field, code) pair rather than blanket-generic (#443).
      expect(find.text('value must be >= 0'), findsNothing);
      expect(find.text('Count: this must be 0 or more.'), findsNWidgets(2));
    },
  );

  group('rejection-code → localized field guidance (#443)', () {
    testWidgets(
      'maps a known (field, code) pair to specific localized guidance instead '
      'of the blanket generic message',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'apiary',
            errorDetail: '{"detail":"one or more ops are invalid","errors":[{"field":"data.hive_count","code":"out_of_range","message":"hive_count must be >= 0"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(
          find.text('Number of hives: this must be 0 or more.'),
          findsOneWidget,
        );
        expect(find.textContaining('hive_count'), findsNothing);
        expect(
          find.text('This change was rejected and needs your attention.'),
          findsNothing,
        );
      },
    );

    testWidgets('renders one line per mapped field problem', (tester) async {
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          entityType: 'todo',
          errorDetail:
              '{"detail":"one or more ops are invalid","errors":['
              '{"field":"data.title","code":"required","message":"title is required"},'
              '{"field":"data.due_date","code":"invalid","message":"due_date must be a YYYY-MM-DD date"}'
              ']}',
        ),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.text('Title: this is required.'), findsOneWidget);
      expect(find.text("Due date: this value isn't valid."), findsOneWidget);
      expect(find.textContaining('due_date'), findsNothing);
    });

    testWidgets(
      'a rejected stock declaration names the field at fault instead of the '
      'generic line (#600)',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'stock_declaration',
            errorDetail:
                '{"detail":"one or more ops are invalid","errors":['
                '{"field":"data.declared_on","code":"required","message":"declared_on is required"},'
                '{"field":"data.total_hive_count","code":"out_of_range","message":"total_hive_count must be >= 0"}'
                ']}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(
          find.text('Declaration date: this is required.'),
          findsOneWidget,
        );
        expect(
          find.text('Total hives: this must be 0 or more.'),
          findsOneWidget,
        );
        expect(find.textContaining('declared_on'), findsNothing);
        expect(find.textContaining('total_hive_count'), findsNothing);
        expect(
          find.text('This change was rejected and needs your attention.'),
          findsNothing,
        );
      },
    );

    testWidgets(
      "an apiary's registration number reaches the screen localized too — the "
      'same column, validated on an apiary op (#600)',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'apiary',
            errorDetail: '{"detail":"one or more ops are invalid","errors":[{"field":"data.registration_number","code":"too_long","message":"registration_number must be at most 50 characters"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(
          find.text('Registration number: this text is too long.'),
          findsOneWidget,
        );
        expect(find.textContaining('registration_number'), findsNothing);
      },
    );

    testWidgets(
      'falls back to the generic message when the server reports a field the '
      'app has no copy for (a new validator can never leak by default)',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'apiary',
            errorDetail: '{"detail":"one or more ops are invalid","errors":[{"field":"data.internal_column","code":"invalid","message":"internal_column must be a widget"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.textContaining('internal_column'), findsNothing);
        expect(
          find.text('This change was rejected and needs your attention.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a malformed error_detail still renders the row with the generic '
      'message rather than throwing or losing the edit',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(id: 'r1', entityType: 'apiary', errorDetail: 'not json at all'),
          // Well-formed JSON, but an errors[] entry missing its `code`: the
          // entry is skipped rather than defaulted, so it can't masquerade
          // as a real issue — and it can't take the whole row down with it.
          _row(
            id: 'r2',
            entityType: 'apiary',
            errorDetail: '{"detail":"x","errors":[{"field":"data.name","message":"name is required"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('needs-fix-r1')), findsOneWidget);
        expect(find.byKey(const Key('needs-fix-r2')), findsOneWidget);
        expect(
          find.text('This change was rejected and needs your attention.'),
          findsNWidgets(2),
        );
        expect(find.textContaining('name is required'), findsNothing);
      },
    );

    testWidgets(
      'falls back to the generic message when the op carries no field detail '
      '(a collateral op of an atomic push, rolled back for a sibling)',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'apiary',
            errorDetail: '{"detail":"one or more ops are invalid","errors":[]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(
          find.text('This change was rejected and needs your attention.'),
          findsOneWidget,
        );
      },
    );
  });

  testWidgets(
    'does not leak a raw snake_case DB column name from the server detail — '
    'shows localized copy instead (#426, now specific per #443)',
    (tester) async {
      // Reproduces the field-tested leak, with the code the journeys
      // validator actually emits for it (validateDefaultAttributes,
      // services/journeys/api/types.go): a rejected journey whose server
      // detail named the `default_attributes` DB column verbatim.
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          entityType: 'journey',
          errorDetail: '{"detail":"validation failed","errors":[{"field":"data.default_attributes","code":"invalid","message":"default_attributes must be a JSON object"}]}',
        ),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('needs-fix-r1')), findsOneWidget);
      // The internal column name must never reach the UI.
      expect(find.textContaining('default_attributes'), findsNothing);
      expect(
        find.text("Defaults for activities: this value isn't valid."),
        findsOneWidget,
      );
    },
  );

  group('client-predicted rejections (#584, FR-OF-2/D-12)', () {
    testWidgets(
      'get the SAME per-field guidance a server rejection gets — the connector '
      'synthesizes the identical (field, code) pairs, so #443\'s mapping '
      'applies with no special case',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'todo',
            errorCode: localValidationFailedCode,
            errorDetail:
                '{"detail":"client-side validation parity check rejected this push",'
                '"errors":[{"field":"data.title","code":"required","message":"title is required"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text('Title: this is required.'), findsOneWidget);
        // Still no raw validation text (#426 holds for both origins).
        expect(find.textContaining('title is required'), findsNothing);
      },
    );

    testWidgets(
      'fall back to "wasn\'t sent yet", NOT "was rejected", when nothing maps — '
      'the server never saw the change, so refusing wording would be wrong',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            errorCode: localValidationFailedCode,
            errorDetail: '{"detail":"client-side validation parity check rejected this push","errors":[]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('needs-fix-r1')), findsOneWidget);
        expect(
          find.text("This change wasn't sent yet — please correct it."),
          findsOneWidget,
        );
        expect(
          find.text('This change was rejected and needs your attention.'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a SERVER rejection with nothing mapped keeps the original wording — the '
      '#584 fallback must not swallow the case it sits beside',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            errorDetail: '{"detail":"one or more ops are invalid","errors":[]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(
          find.text('This change was rejected and needs your attention.'),
          findsOneWidget,
        );
        expect(
          find.text("This change wasn't sent yet — please correct it."),
          findsNothing,
        );
      },
    );
  });

  testWidgets(
    'a code the app has no copy for still degrades to the localized generic '
    'message, so a new server validator cannot leak (#426/#443)',
    (tester) async {
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          entityType: 'journey',
          errorDetail: '{"detail":"validation failed","errors":[{"field":"data.default_attributes","code":"invalid_type","message":"default_attributes must be a JSON object"}]}',
        ),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.textContaining('default_attributes'), findsNothing);
      expect(
        find.text('This change was rejected and needs your attention.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Dismiss deletes the row and it disappears live', (tester) async {
    final store = _FakeRejectedStore([_row(id: 'r1')]);
    await tester.pumpWidget(_harness(store));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('needs-fix-r1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('needs-fix-dismiss-r1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('needs-fix-dismiss-confirm')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('needs-fix-r1')), findsNothing);
    expect(find.byKey(const Key('needs-fix-empty')), findsOneWidget);
  });

  testWidgets(
    'tapping Dismiss twice while the first dismiss is still in flight only '
    'issues one delete (#380)',
    (tester) async {
      final store = _FakeRejectedStore([
        {..._row(id: 'r1'), 'op': 'delete'},
      ], executeDelay: const Duration(milliseconds: 50));
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-dismiss-r1')));
      await tester.pump();
      // Second tap lands while the first DELETE is still in flight.
      await tester.tap(
        find.byKey(const Key('needs-fix-dismiss-r1')),
        warnIfMissed: false,
      );
      await tester.pump();

      await tester.pumpAndSettle();
      expect(store.executeCalls, 1);
      expect(find.byKey(const Key('needs-fix-r1')), findsNothing);
    },
  );

  testWidgets('a counter\'s Fix opens the apiary, where counters are edited '
      '(#644)', (tester) async {
    final store = _FakeRejectedStore([
      _row(id: 'r1', fixApiaryId: 'apiary-42'),
    ]);
    await tester.pumpWidget(_harness(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
    await tester.pumpAndSettle();

    expect(find.text('apiary apiary-42'), findsOneWidget);
  });

  for (final (locale, title, problem) in const [
    ('en', 'Count change: Supers', 'Count: the highest value is 1000.'),
    ('pt', 'Alteração de contagem: Alças', 'Contagem: o valor máximo é 1000.'),
  ]) {
    testWidgets('a refused counter names the counter and the limit ($locale) '
        '(#644)', (tester) async {
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          payload: '{"data":{"counter_type":"super","value":1001}}',
          errorDetail: '{"errors":[{"field":"data.value","code":"too_large"}]}',
        ),
      ]);
      await tester.pumpWidget(_harness(store, locale: Locale(locale)));
      await tester.pumpAndSettle();

      expect(find.text(title), findsOneWidget);
      expect(find.text(problem), findsOneWidget);
    });
  }

  testWidgets('Fix deep-links to the offending apiary\'s edit screen', (
    tester,
  ) async {
    final store = _FakeRejectedStore([
      _row(id: 'r1', entityType: 'apiary', fixApiaryId: 'apiary-42'),
    ]);
    await tester.pumpWidget(_harness(store));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
    await tester.pumpAndSettle();

    // Landed on the apiaryEdit route for the owning apiary.
    expect(find.text('edit apiary-42'), findsOneWidget);
  });

  group('entity labels (#379: everything but apiary_counter used to fall '
      'through to "Apiary change")', () {
    // One row per test (rather than all six in a single list) — a single
    // ListView with all six rows overflows the default test viewport, and
    // ListView.builder only builds what's actually laid out, so an
    // off-screen row's text isn't in the tree to find at all (not merely
    // hidden) without scrolling first.
    for (final MapEntry(key: entityType, value: expectedLabel) in const {
      'apiary': 'Apiary change',
      'apiary_counter': 'Hive count change',
      'stock_declaration': 'Stock declaration change',
      'activity': 'Activity change',
      'journey': 'Journey change',
      'journey_plan_item': 'Journey plan change',
      'todo': 'Todo change',
    }.entries) {
      testWidgets('shows "$expectedLabel" for entityType "$entityType"', (
        tester,
      ) async {
        final store = _FakeRejectedStore([
          _row(id: 'r1', entityType: entityType),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text(expectedLabel), findsOneWidget);
      });
    }

    testWidgets('an unrecognized entity type falls back to the apiary label '
        '(preserves the previous safety-net behavior)', (tester) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1', entityType: 'something_new'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.text('Apiary change'), findsOneWidget);
    });
  });

  group('payload-derived display name (#379 fix plan item 4)', () {
    testWidgets(
      'shows the record\'s own name alongside the entity label when the '
      'payload carries one',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'journey',
            payload: '{"data":{"name":"Spring Round"}}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text('Journey change · Spring Round'), findsOneWidget);
      },
    );

    testWidgets("localizes an activity's wire type rather than printing it raw "
        '(#443 — the row used to read "Activity change · harvest")', (
      tester,
    ) async {
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          entityType: 'activity',
          payload: '{"data":{"type":"harvest"}}',
        ),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.text('Activity change · Honey harvest'), findsOneWidget);
      // The raw wire enum must not be what's rendered. ("Honey harvest"
      // legitimately contains "harvest", so assert on the exact raw title
      // the old behavior produced rather than on a substring.)
      expect(find.text('Activity change · harvest'), findsNothing);
    });

    testWidgets(
      'falls back to the plain entity label for an activity type this client '
      "version doesn't know, rather than showing the raw identifier",
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'activity',
            payload: '{"data":{"type":"some_new_type"}}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text('Activity change'), findsOneWidget);
        expect(find.textContaining('some_new_type'), findsNothing);
      },
    );

    testWidgets(
      'falls back to the plain entity label when the payload carries no '
      'name/title/type field',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(id: 'r1', entityType: 'journey', payload: '{"data":{}}'),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text('Journey change'), findsOneWidget);
      },
    );

    testWidgets(
      'a stock declaration keeps the plain entity label — none of its payload '
      'fields is an already-human name, so none may reach the title (#600, '
      "the stock-declaration counterpart of #443's raw-activity-type leak)",
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'stock_declaration',
            payload:
                '{"data":{"declared_on":"2026-09-14","total_hive_count":12,'
                '"registration_number":"PT-12345","notes":"annual"}}',
            // The helper's default detail is an apiary_counter's field, which
            // validateDeclarationOp could never emit — use a real declaration
            // rejection so the whole fixture is one the server could produce.
            errorDetail: '{"detail":"one or more ops are invalid","errors":[{"field":"data.declared_on","code":"invalid","message":"declared_on must be a date in YYYY-MM-DD form"}]}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        expect(find.text('Stock declaration change'), findsOneWidget);
        // Neither the ISO wire date (unlocalized in EN *and* PT) nor the
        // registration number may be appended to the row title. The number
        // shows once, as a labelled kept value (#990).
        expect(find.textContaining('2026-09-14'), findsNothing);
        expect(
          find.textContaining('Registration number: PT-12345'),
          findsOneWidget,
        );
        expect(find.textContaining('PT-12345'), findsOneWidget);
        expect(find.textContaining('·'), findsNothing);
      },
    );
  });

  group('per-entity Fix routing (#379 fix plan item 5)', () {
    testWidgets('a journey rejection\'s Fix opens the journey edit screen', (
      tester,
    ) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1', entityType: 'journey', fixApiaryId: 'journey-1'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
      await tester.pumpAndSettle();

      expect(find.text('edit journey journey-1'), findsOneWidget);
    });

    testWidgets('a stock declaration rejection\'s Fix opens the log, saying '
        'where it came from (#819)', (tester) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1', entityType: 'stock_declaration', fixApiaryId: 'sd-1'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
      await tester.pumpAndSettle();

      expect(find.text('/stock-declarations?from=needs-fix'), findsOneWidget);
    });

    testWidgets('a todo rejection\'s Fix opens the todo edit screen', (
      tester,
    ) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1', entityType: 'todo', fixApiaryId: 'todo-1'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
      await tester.pumpAndSettle();

      expect(find.text('edit todo todo-1'), findsOneWidget);
    });

    testWidgets('an activity rejection\'s Fix opens the activity on its apiary '
        '(#1014)', (tester) async {
      final store = _FakeRejectedStore([
        _row(
          id: 'r1',
          entityType: 'activity',
          fixApiaryId: 'activity-1',
          payload: '{"data":{"apiary_id":"apiary-7"}}',
        ),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
      await tester.pumpAndSettle();

      expect(find.text('edit activity activity-1 on apiary-7'), findsOneWidget);
    });

    testWidgets('no Fix for an activity whose apiary is not known', (
      tester,
    ) async {
      final store = _FakeRejectedStore([
        _row(id: 'r1', entityType: 'activity', fixApiaryId: 'activity-1'),
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('needs-fix-fix-r1')), findsNothing);
      expect(find.byKey(const Key('needs-fix-dismiss-r1')), findsOneWidget);
    });

    testWidgets('no Fix for a new stock declaration that has left the device', (
      tester,
    ) async {
      final store = _FakeRejectedStore([
        {..._row(id: 'r1', entityType: 'stock_declaration'), 'op': 'put'},
      ]);
      await tester.pumpWidget(_harness(store));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('needs-fix-fix-r1')), findsNothing);
    });

    testWidgets(
      'a journey_plan_item rejection\'s Fix opens the owning journey\'s '
      'detail screen, using journey_id from the payload',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'journey_plan_item',
            fixApiaryId: 'plan-item-1',
            payload: '{"data":{"journey_id":"journey-9"}}',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
        await tester.pumpAndSettle();

        expect(find.text('journey detail journey-9'), findsOneWidget);
      },
    );

    testWidgets(
      'a journey_plan_item rejection with no journey_id in its payload '
      'falls back to the Journeys tab root rather than a dead end',
      (tester) async {
        final store = _FakeRejectedStore([
          _row(
            id: 'r1',
            entityType: 'journey_plan_item',
            fixApiaryId: 'plan-item-1',
          ),
        ]);
        await tester.pumpWidget(_harness(store));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('needs-fix-fix-r1')));
        await tester.pumpAndSettle();

        expect(find.text('journeys list'), findsOneWidget);
      },
    );
  });

  // #773 (FR-UX-2, FR-AX-1): the list padded a flat `symmetric(vertical: 8)`,
  // so its last card ran to the window floor.
  //
  // This screen raises no toast of its own, which is exactly why it is worth
  // stating rather than skipping: it is a normal route outside the shell, and
  // a `ScaffoldMessenger` re-presents its queue in whatever `Scaffold` is up
  // (`ScaffoldMessengerState._register`) — so the "Sync started" toast raised
  // on the account screen this list is reached from is still on screen when
  // the list replaces it. Asserted structurally for the same reason the
  // history timeline is: there is no message of this screen's own to measure.
  group('the bottom chrome band (#773, FR-UX-2)', () {
    for (final textScale in [1.0, 2.0]) {
      testWidgets(
        'the list reserves the bottom chrome band under its last card, at '
        '${textScale}x text',
        (tester) async {
          useFieldPhone(tester, textScale: textScale);
          await tester.pumpWidget(
            _harness(
              _FakeRejectedStore([for (var i = 0; i < 6; i++) _row(id: 'r$i')]),
            ),
          );
          await tester.pumpAndSettle();

          await scrollToEnd(tester, find.byType(ListView));

          expectReservesBottomBand(
            tester,
            lastRow: find.byKey(const Key('needs-fix-r5')),
            scrollable: find.byType(ListView),
            reason:
                'a rejected write is the one thing on this screen the user '
                'has to act on — the last card cannot end under a toast',
          );
        },
      );
    }
  });
}

/// Wraps [SyncNeedsFixScreen] in a router carrying every route its "Fix"
/// action can navigate to per entity type (#379's fix plan item 5 — see
/// `sync_needs_fix_screen.dart`'s `_navigateToFix`), plus `/account`, with
/// the repository backed by the in-memory [store].
Widget _harness(_FakeRejectedStore store, {Locale? locale}) {
  final router = GoRouter(
    initialLocation: '/sync-needs-fix',
    routes: [
      GoRoute(
        path: '/sync-needs-fix',
        name: 'syncNeedsFix',
        builder: (context, state) => const SyncNeedsFixScreen(),
      ),
      GoRoute(
        path: '/apiaries/:id/edit',
        name: 'apiaryEdit',
        builder: (context, state) =>
            Scaffold(body: Text('edit ${state.pathParameters['id']}')),
      ),
      GoRoute(
        path: '/apiaries/:id',
        name: 'apiaryDetail',
        builder: (context, state) =>
            Scaffold(body: Text('apiary ${state.pathParameters['id']}')),
      ),
      GoRoute(
        path: '/stock-declarations',
        name: 'stockDeclarations',
        builder: (context, state) => Scaffold(body: Text('${state.uri}')),
      ),
      GoRoute(
        path: '/journeys',
        name: 'journeys',
        builder: (context, state) =>
            const Scaffold(body: Text('journeys list')),
      ),
      GoRoute(
        path: '/journeys/:id',
        name: 'journeyDetail',
        builder: (context, state) => Scaffold(
          body: Text('journey detail ${state.pathParameters['id']}'),
        ),
      ),
      GoRoute(
        path: '/journeys/:id/edit',
        name: 'journeyEdit',
        builder: (context, state) =>
            Scaffold(body: Text('edit journey ${state.pathParameters['id']}')),
      ),
      GoRoute(
        path: '/todos/:id/edit',
        name: 'todoEdit',
        builder: (context, state) =>
            Scaffold(body: Text('edit todo ${state.pathParameters['id']}')),
      ),
      GoRoute(
        path: '/apiaries/:id/activities/:activityId',
        name: 'activityEdit',
        builder: (context, state) => Scaffold(
          body: Text(
            'edit activity ${state.pathParameters['activityId']} on '
            '${state.pathParameters['id']}',
          ),
        ),
      ),
      GoRoute(
        path: '/activities',
        name: 'activities',
        builder: (context, state) =>
            const Scaffold(body: Text('activities list')),
      ),
      GoRoute(
        path: '/account',
        name: 'account',
        builder: (context, state) => const Scaffold(body: Text('account')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      memberNamesProvider.overrideWith((ref) async => <String, String>{}),
      syncRejectedRepositoryProvider.overrideWith(
        (ref) => SyncRejectedRepository(store),
      ),
    ],
    child: MaterialApp.router(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      routerConfig: router,
    ),
  );
}

Map<String, Object?> _row({
  required String id,
  String entityType = 'apiary_counter',
  String fixApiaryId = 'apiary-1',
  String? payload,
  String? errorDetail,
  String errorCode = 'validation.failed',
}) => {
  'id': id,
  'entity_type': entityType,
  'fix_apiary_id': fixApiaryId,
  'op': 'patch',
  'payload': payload ?? '{}',
  'error_code': errorCode,
  'error_detail': errorDetail ?? '{"detail":"one or more ops are invalid","errors":[{"field":"data.value","code":"out_of_range","message":"value must be >= 0"}]}',
  'rejected_at': '2026-07-14T10:00:00Z',
};

/// In-memory [LocalStoreEngine] interpreting only the two `sync_rejected_ops`
/// shapes [SyncRejectedRepository] issues: the watch SELECT (list + count) and
/// the DELETE-by-id. Re-emits watches on every delete so the list updates live.
class _FakeRejectedStore implements AtomicLocalStore {
  _FakeRejectedStore(this.rows, {this.executeDelay});

  final List<Map<String, Object?>> rows;
  final _changes = StreamController<void>.broadcast();

  /// Artificial delay before [execute] applies its mutation — lets a test
  /// simulate a slow dismiss and tap twice before the first call resolves
  /// (#380's double-dismiss regression guard).
  final Duration? executeDelay;
  int executeCalls = 0;
  final inserts = <(String, List<Object?>)>[];

  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) async* {
    List<Map<String, Object?>> select() =>
        sql.toUpperCase().contains('COUNT(*)')
        ? [
            {'c': rows.length},
          ]
        : List<Map<String, Object?>>.from(rows);
    yield select();
    yield* _changes.stream.map((_) => select());
  }

  @override
  Future<void> transaction(
    Future<void> Function(LocalWrite write, LocalRead read) body,
  ) => body(
    execute,
    (sql, [args = const []]) async => [
      for (final row in rows)
        if (args.contains(row['id'])) row,
    ],
  );

  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {
    executeCalls++;
    if (sql.trim().toUpperCase().startsWith('DELETE FROM SYNC_REJECTED_OPS')) {
      if (executeDelay != null) await Future<void>.delayed(executeDelay!);
      rows.removeWhere((r) => r['id'] == args[0]);
      _changes.add(null);
    } else if (sql.startsWith('INSERT OR REPLACE INTO ')) {
      inserts.add((sql, args));
    } else {
      throw UnsupportedError('_FakeRejectedStore.execute: $sql');
    }
  }

  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async => null;

  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => List<Map<String, Object?>>.from(rows);

  @override
  Future<void> clear() async {
    rows.clear();
    _changes.add(null);
  }
}
