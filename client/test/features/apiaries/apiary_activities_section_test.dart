import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/activities/activity_filters.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Fixtures mirroring apiary_detail_screen_test.dart's own (file-private
/// there, so re-declared here).
class _CompleteProfileController extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'test-user',
    name: 'Test User',
    email: 'test@example.com',
    locale: 'en',
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

class _ExistingOrganizationController extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'test-org',
    name: 'Test Apiary Co.',
    address: '',
    createdBy: 'test-user',
    role: 'admin',
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

const _apiary = Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3);

Activity _activity(
  String id, {
  String type = 'generic',
  required String date,
  String? performedBy,
  Map<String, dynamic> attributes = const {},
}) => Activity(
  id: id,
  apiaryId: 'a1',
  type: type,
  occurredAt: date,
  attributes: attributes,
  performedBy: performedBy,
);

Widget _buildApp({required List<Activity> activities}) {
  return ProviderScope(
    overrides: [
      isAuthenticatedProvider.overrideWithValue(true),
      apiariesStreamProvider.overrideWith(
        (ref) => Stream.value(const [_apiary]),
      ),
      // Tasks is the app's landing screen now (#427, D-29) — stub its stream
      // so booting the app renders the Todos tab without hanging on the real,
      // never-resolving todos repository chain.
      todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
      apiaryByIdProvider.overrideWith((ref, id) => Stream.value(_apiary)),
      apiaryCountersProvider.overrideWith(
        (ref, id) => Stream.value(const <ApiaryCounter>[]),
      ),
      activitiesByApiaryProvider.overrideWith(
        (ref, apiaryId) => Stream.value(activities),
      ),
      profileProvider.overrideWith(_CompleteProfileController.new),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
    ],
    child: const BeekeepingitApp(),
  );
}

Future<void> _openDetail(
  WidgetTester tester, {
  required List<Activity> activities,
}) async {
  await tester.pumpWidget(_buildApp(activities: activities));
  await tester.pumpAndSettle();
  // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
  // tab before interacting with the apiaries list.
  await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('apiary-a1')));
  await tester.pumpAndSettle();
}

void main() {
  group('apiary detail activities section (#42, FR-AC-5)', () {
    testWidgets('lists every activity for this apiary', (tester) async {
      await _openDetail(
        tester,
        activities: [
          _activity('1', type: 'harvest', date: '2026-06-01'),
          _activity('2', type: 'feeding', date: '2026-06-02'),
        ],
      );

      expect(
        find.byKey(const Key('apiary-detail-activities-section')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('activity-1')), findsOneWidget);
      expect(find.byKey(const Key('activity-2')), findsOneWidget);
    });

    testWidgets(
      'shows the empty state when the apiary has no activities at all',
      (tester) async {
        await _openDetail(tester, activities: const []);

        expect(
          find.text('No activities logged for this apiary yet.'),
          findsOneWidget,
        );
      },
    );

    group('embedded preview cap (perf: shrink-wrapped list, PR #305 review)', () {
      testWidgets(
        'renders every activity inline when at or below the 5-item cap',
        (tester) async {
          await _openDetail(
            tester,
            activities: [
              for (var i = 1; i <= 5; i++) _activity('$i', date: '2026-06-0$i'),
            ],
          );

          for (var i = 1; i <= 5; i++) {
            expect(find.byKey(Key('activity-$i')), findsOneWidget);
          }
          // No "view all" row when nothing is hidden.
          expect(find.byKey(const Key('activity-list-view-all')), findsNothing);
        },
      );

      testWidgets(
        'caps at 5 rows and offers "view all" when the apiary has more',
        (tester) async {
          await _openDetail(
            tester,
            activities: [
              for (var i = 1; i <= 8; i++)
                _activity(
                  'a$i',
                  // Newest-first: descending dates so a1..a5 are the newest.
                  date: '2026-06-${(20 - i).toString().padLeft(2, '0')}',
                ),
            ],
          );

          // Only the newest 5 render inline; the surplus 3 are deferred.
          for (var i = 1; i <= 5; i++) {
            expect(find.byKey(Key('activity-a$i')), findsOneWidget);
          }
          for (var i = 6; i <= 8; i++) {
            expect(find.byKey(Key('activity-a$i')), findsNothing);
          }
          expect(
            find.byKey(const Key('activity-list-view-all')),
            findsOneWidget,
          );
          // The label reports the full filtered count, not the capped 5.
          expect(find.text('View all 8 activities'), findsOneWidget);
        },
      );

      testWidgets(
        '"view all" opens the full per-apiary activities screen listing all rows',
        (tester) async {
          await _openDetail(
            tester,
            activities: [
              for (var i = 1; i <= 8; i++)
                _activity(
                  'a$i',
                  date: '2026-06-${(20 - i).toString().padLeft(2, '0')}',
                ),
            ],
          );

          final viewAll = find.byKey(const Key('activity-list-view-all'));
          await tester.ensureVisible(viewAll);
          await tester.pumpAndSettle();
          await tester.tap(viewAll);
          await tester.pumpAndSettle();

          // The full screen carries an AppBar titled with the apiary name and,
          // being non-shrink-wrapped, renders rows beyond the preview cap.
          expect(
            find.widgetWithText(SectionHeader, 'Serra Norte'),
            findsOneWidget,
          );
          expect(find.byKey(const Key('activity-list-view-all')), findsNothing);
          // A previously-hidden row is now visible (scroll it into view).
          final hidden = find.byKey(const Key('activity-a8'));
          await tester.scrollUntilVisible(hidden, 200);
          expect(hidden, findsOneWidget);
        },
      );
    });

    group('type filter', () {
      testWidgets('selecting a type shows only matching activities', (
        tester,
      ) async {
        await _openDetail(
          tester,
          activities: [
            _activity('1', type: 'harvest', date: '2026-06-01'),
            _activity('2', type: 'feeding', date: '2026-06-02'),
          ],
        );

        final typeFilter = find.byKey(const Key('activity-filter-type-field'));
        await tester.ensureVisible(typeFilter);
        await tester.pumpAndSettle();
        await tester.tap(typeFilter);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Honey harvest').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-1')), findsOneWidget);
        expect(find.byKey(const Key('activity-2')), findsNothing);
      });

      testWidgets(
        'a type matching nothing shows the filter no-results state, not the '
        'plain empty state',
        (tester) async {
          await _openDetail(
            tester,
            activities: [_activity('1', type: 'feeding', date: '2026-06-02')],
          );

          final typeFilter = find.byKey(
            const Key('activity-filter-type-field'),
          );
          await tester.ensureVisible(typeFilter);
          await tester.pumpAndSettle();
          await tester.tap(typeFilter);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Honey harvest').last);
          await tester.pumpAndSettle();

          expect(
            find.text('No activities match your filters.'),
            findsOneWidget,
          );
          expect(
            find.text('No activities logged for this apiary yet.'),
            findsNothing,
          );
        },
      );
    });

    group('date-range filter', () {
      testWidgets(
        'setting a date range keeps only activities within it (inclusive)',
        (tester) async {
          await _openDetail(
            tester,
            activities: [
              _activity('inside', date: '2026-06-05'),
              _activity('outside', date: '2026-01-01'),
            ],
          );

          final container = ProviderScope.containerOf(
            tester.element(find.byType(BeekeepingitApp)),
          );
          container
              .read(activityDateRangeFilterProvider('a1').notifier)
              .state = ActivityDateRange(
            start: DateTime(2026, 6, 1),
            end: DateTime(2026, 6, 10),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('activity-inside')), findsOneWidget);
          expect(find.byKey(const Key('activity-outside')), findsNothing);
        },
      );

      testWidgets('the clear button resets an active date-range filter', (
        tester,
      ) async {
        await _openDetail(
          tester,
          activities: [_activity('1', date: '2026-06-05')],
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(BeekeepingitApp)),
        );
        container
            .read(activityDateRangeFilterProvider('a1').notifier)
            .state = ActivityDateRange(
          start: DateTime(2020, 1, 1),
          end: DateTime(2020, 1, 2),
        );
        await tester.pumpAndSettle();

        expect(find.text('No activities match your filters.'), findsOneWidget);

        // The clear button sits below the fold on the apiary detail page's
        // scroll view at the default test viewport — scroll it into view
        // before tapping (mirrors add_activity_screen_test.dart's own
        // ensureVisible use for its save button).
        final clearButton = find.byKey(
          const Key('activity-filter-clear-button'),
        );
        await tester.ensureVisible(clearButton);
        await tester.pumpAndSettle();
        await tester.tap(clearButton);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-1')), findsOneWidget);
      });
    });

    testWidgets(
      'type and date-range filters combine (#42 AC: filters can be combined)',
      (tester) async {
        await _openDetail(
          tester,
          activities: [
            _activity('match', type: 'harvest', date: '2026-06-05'),
            _activity('wrong-date', type: 'harvest', date: '2020-01-01'),
            _activity('wrong-type', type: 'feeding', date: '2026-06-05'),
          ],
        );

        final container = ProviderScope.containerOf(
          tester.element(find.byType(BeekeepingitApp)),
        );
        container.read(activityTypeFilterProvider('a1').notifier).state =
            'harvest';
        container
            .read(activityDateRangeFilterProvider('a1').notifier)
            .state = ActivityDateRange(
          start: DateTime(2026, 6, 1),
          end: DateTime(2026, 6, 10),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-match')), findsOneWidget);
        expect(find.byKey(const Key('activity-wrong-date')), findsNothing);
        expect(find.byKey(const Key('activity-wrong-type')), findsNothing);
      },
    );

    group('attribution (#44, FR-TEN-2)', () {
      testWidgets('shows "You" for an activity performed by the current user', (
        tester,
      ) async {
        await _openDetail(
          tester,
          activities: [
            _activity('1', date: '2026-06-01', performedBy: 'test-user'),
          ],
        );

        expect(find.text('You'), findsOneWidget);
      });

      testWidgets(
        'shows a distinguishable placeholder for another performer, not "You"',
        (tester) async {
          await _openDetail(
            tester,
            activities: [
              _activity('1', date: '2026-06-01', performedBy: 'other-aaaaaaaa'),
            ],
          );

          expect(find.text('You'), findsNothing);
          expect(find.textContaining('Member'), findsOneWidget);
        },
      );

      testWidgets('attribution is shown per row for a multi-activity list', (
        tester,
      ) async {
        await _openDetail(
          tester,
          activities: [
            _activity('mine', date: '2026-06-01', performedBy: 'test-user'),
            _activity(
              'theirs',
              date: '2026-06-02',
              performedBy: 'other-bbbbbbbb',
            ),
          ],
        );

        expect(find.text('You'), findsOneWidget);
        expect(find.textContaining('Member'), findsOneWidget);
      });
    });
  });
}
