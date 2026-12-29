import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/activities/add_activity_screen.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/journeys/journey_status.dart';
import 'package:beekeepingit_client/features/journeys/journeys_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/app_shell.dart';
import 'package:beekeepingit_client/theming/app_theme.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';
import '../../support/reveal_order_matchers.dart';

/// A no-op [LocalStoreEngine] — [_FakeActivitiesRepository] overrides every
/// method the form touches, so the superclass's store is never actually
/// used. Mirrors apiary_form_screen_test.dart's identical fixture.
class _NoopLocalStore implements LocalStoreEngine {
  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) => const Stream.empty();
  @override
  Future<Map<String, Object?>?> getOptional(
    String sql, [
    List<Object?> args = const [],
  ]) async => null;
  @override
  Future<List<Map<String, Object?>>> getAll(
    String sql, [
    List<Object?> args = const [],
  ]) async => const [];
  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}
  @override
  Future<void> clear() async {}
}

class _CreatedActivity {
  _CreatedActivity(
    this.apiaryId,
    this.type,
    this.occurredAt,
    this.attributes, [
    this.journeyId,
  ]);
  final String apiaryId;
  final String type;
  final String occurredAt;
  final Map<String, dynamic> attributes;
  final String? journeyId;
}

class _UpdatedActivity {
  _UpdatedActivity(
    this.id,
    this.type,
    this.occurredAt,
    this.attributes,
    this.journeyId,
  );
  final String id;
  final String type;
  final String occurredAt;
  final Map<String, dynamic> attributes;
  final String? journeyId;
}

/// Records `create()`/`update()`/`delete()` calls so the save/edit/delete
/// paths can be asserted without a real PowerSync backend, mirroring
/// apiary_form_screen_test.dart's `_FakeApiariesRepository` — including its
/// `throwOn*` flags (HIGH-finding precedent: a test drives a failing
/// update/delete/getById without a real backend to prove the form catches
/// the error and resets `_busy` rather than hanging or crashing).
class _FakeActivitiesRepository extends ActivitiesRepository {
  _FakeActivitiesRepository({
    this.throwOnCreate = false,
    this.throwOnUpdate = false,
    this.throwOnDelete = false,
    this.throwOnGetById = false,
    this.existing,
  }) : super(_NoopLocalStore());

  final bool throwOnCreate;
  final bool throwOnUpdate;
  final bool throwOnDelete;
  bool throwOnGetById;
  final Activity? existing;

  final List<_CreatedActivity> created = [];
  final List<_UpdatedActivity> updated = [];
  bool deleteCalled = false;

  @override
  Future<Activity?> getById(String id) async {
    if (throwOnGetById) throw Exception('boom-load');
    return existing;
  }

  @override
  Future<String> create({
    required String apiaryId,
    required String type,
    required String occurredAt,
    required Map<String, dynamic> attributes,
    String? journeyId,
  }) async {
    if (throwOnCreate) throw Exception('boom-create');
    created.add(
      _CreatedActivity(apiaryId, type, occurredAt, attributes, journeyId),
    );
    return 'fake-${created.length - 1}';
  }

  @override
  Future<void> update(
    String id, {
    required String type,
    required String occurredAt,
    required Map<String, dynamic> attributes,
    required String? journeyId,
  }) async {
    if (throwOnUpdate) throw Exception('boom-update');
    updated.add(_UpdatedActivity(id, type, occurredAt, attributes, journeyId));
  }

  @override
  Future<void> delete(String id) async {
    if (throwOnDelete) throw Exception('boom-delete');
    deleteCalled = true;
  }
}

class _CreatedJourney {
  _CreatedJourney(
    this.name,
    this.mainActivityType,
    this.apiaryIds, [
    this.defaultAttributes = const {},
  ]);
  final String name;
  final String mainActivityType;
  final List<String> apiaryIds;
  final Map<String, dynamic> defaultAttributes;
}

/// A [JourneysRepository] fake for the #46 journey-picker section on the
/// add-activity form — mirrors `_FakeActivitiesRepository`'s own
/// record-and-return convention. [matches] is the CANNED candidate set
/// [watchMatching] returns regardless of the apiaryId/activityType/
/// organizationId it's called with — the real SQL-level apiary+type
/// filtering is covered by journeys_repository_test.dart's own
/// `watchMatching` tests; this fake only needs to drive the picker's
/// behavior (auto-select/deselect/switch/closed-confirm) given a fixed
/// candidate list, same as journey_form_screen_test.dart's
/// `_FakeJourneysRepository` fakes create/update/close/delete without
/// re-deriving any real persistence.
class _AddedPlanApiary {
  _AddedPlanApiary(this.journeyId, this.apiaryId);
  final String journeyId;
  final String apiaryId;
}

class _FakeJourneysRepository extends JourneysRepository {
  _FakeJourneysRepository({
    this.matches = const [],
    this.unplannedMatches = const [],
    this.throwOnCreate = false,
    this.throwOnAddApiaryToPlan = false,
    Map<String, Journey>? journeysById,
  }) : journeysById =
           journeysById ??
           {
             for (final j in [...matches, ...unplannedMatches]) j.id: j,
           },
       super(_NoopLocalStore());

  final List<Journey> matches;

  /// The canned relaxed candidate set (#440, D-31) [watchTypeMatchingUnplanned]
  /// returns — open, type-matching journeys that did NOT plan this apiary,
  /// revealed behind the picker's "show unplanned" toggle. The real SQL-level
  /// filtering is covered by journeys_repository_test.dart; this fake only
  /// drives the picker/save behavior given a fixed list.
  final List<Journey> unplannedMatches;
  final bool throwOnCreate;

  /// #440/D-31: drives the "plan-grow fails BEFORE the activity is written"
  /// ordering test — a throwing [addApiaryToPlan] must abort `_save` before
  /// any activity `create()` runs (no duplicate-activity retry hazard).
  final bool throwOnAddApiaryToPlan;
  final Map<String, Journey> journeysById;

  /// Thrown by [getById] when set.
  Object? getByIdFailure;

  final List<_CreatedJourney> created = [];

  /// Records [addApiaryToPlan] calls (#440, D-31) so the plan-growth-on-save
  /// path can be asserted without a real backend.
  final List<_AddedPlanApiary> addedPlanApiaries = [];

  @override
  Stream<List<Journey>> watchMatching({
    required String apiaryId,
    required String activityType,
    required String? organizationId,
  }) => Stream.value(matches);

  @override
  Stream<List<Journey>> watchTypeMatchingUnplanned({
    required String apiaryId,
    required String activityType,
    required String? organizationId,
  }) => Stream.value(unplannedMatches);

  @override
  Future<void> addApiaryToPlan(String journeyId, String apiaryId) async {
    if (throwOnAddApiaryToPlan) throw Exception('boom-add-plan');
    addedPlanApiaries.add(_AddedPlanApiary(journeyId, apiaryId));
  }

  @override
  Future<Journey?> getById(String id) async {
    if (getByIdFailure case final failure?) throw failure;
    return journeysById[id];
  }

  @override
  Future<String> create({
    required String name,
    required String mainActivityType,
    required List<String> apiaryIds,
    Map<String, dynamic> defaultAttributes = const {},
  }) async {
    if (throwOnCreate) throw Exception('boom-journey-create');
    created.add(
      _CreatedJourney(name, mainActivityType, apiaryIds, defaultAttributes),
    );
    return 'new-journey-${created.length - 1}';
  }
}

Profile _profileWithLocale(String locale) => Profile(
  id: 'test-user',
  name: 'Test User',
  email: 'test@example.com',
  locale: locale,
  profileComplete: true,
  createdAt: DateTime.utc(2026, 1, 1),
  updatedAt: DateTime.utc(2026, 1, 1),
);

class _CompleteProfileController extends ProfileController {
  @override
  Future<Profile> build() async => _profileWithLocale('en');
}

/// The same complete profile, in Portuguese — the app's UI locale is derived
/// from the stored profile `locale` (`localeProvider`), so this is how a
/// test drives the whole app in pt rather than hand-building a `MaterialApp`
/// that bypasses the real wiring (#623, NFR-I18N-1, C-2).
class _PortugueseProfileController extends ProfileController {
  @override
  Future<Profile> build() async => _profileWithLocale('pt');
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

const _apiary = Apiary(id: 'a1', name: 'Monte Alto', hiveCount: 4);

/// Returns a fixed apiary from [getById] so the #424 create-mode
/// `hives_involved` prefill can read a hive count without a real PowerSync
/// backend — mirrors `_FakeActivitiesRepository`'s record-and-return
/// convention, including its `throwOnGetById` precedent for driving the
/// "lookup fails, form must stay usable" path. Every other method is
/// inherited untouched (the form only calls [getById]). A null [_apiary]
/// stands in for a since-deleted apiary.
class _FakeApiariesRepository extends ApiariesRepository {
  _FakeApiariesRepository(this._apiary, {this.throwOnGetById = false})
    : super(_NoopLocalStore());

  final Apiary? _apiary;
  final bool throwOnGetById;

  @override
  Future<Apiary?> getById(String id, {required String? organizationId}) async {
    if (throwOnGetById) throw Exception('boom-apiary-load');
    return _apiary;
  }
}

Widget _buildApp({
  required _FakeActivitiesRepository repo,
  _FakeJourneysRepository? journeysRepo,
  Apiary apiary = _apiary,
  _FakeApiariesRepository? apiariesRepo,
  bool portuguese = false,
}) {
  return ProviderScope(
    overrides: [
      isAuthenticatedProvider.overrideWithValue(true),
      apiariesStreamProvider.overrideWith((ref) => Stream.value([apiary])),
      // Tasks is the app's landing screen now (#427, D-29) — stub its stream
      // so booting the app renders the Todos tab without hanging on the real,
      // never-resolving todos repository chain.
      todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
      apiaryByIdProvider.overrideWith((ref, id) => Stream.value(apiary)),
      // #424: the create-mode prefill reads the apiary's hive count via
      // apiariesRepositoryProvider.getById — override it (default: the same
      // fixture the list/detail streams use) so it never hangs on the real,
      // never-resolving powerSyncProvider chain a bare provider would await.
      // Tests exercising the "lookup fails / apiary gone" paths inject their
      // own fake here (a throwing one, or one returning null).
      apiariesRepositoryProvider.overrideWith(
        (ref) async => apiariesRepo ?? _FakeApiariesRepository(apiary),
      ),
      // The detail screen's activities section (#42) — overridden with an
      // empty stream so navigating there doesn't hang on the real
      // (never-resolving here) activitiesRepositoryProvider chain and its
      // ActivityListView loading spinner.
      activitiesByApiaryProvider.overrideWith(
        (ref, id) => Stream.value(const <Activity>[]),
      ),
      profileProvider.overrideWith(
        portuguese
            ? _PortugueseProfileController.new
            : _CompleteProfileController.new,
      ),
      // Hermetic member-name roster (#44) — see apiary_detail_screen_test.
      memberNamesProvider.overrideWith((ref) async => const <String, String>{}),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
      activitiesRepositoryProvider.overrideWith((ref) async => repo),
      // #46: the journey-picker section's journeyMatchesProvider chain —
      // overridden (default: no candidates) so it never hangs on the real,
      // never-resolving _NoopLocalStore-backed watchMatching() a bare
      // JourneysRepository would produce.
      journeysRepositoryProvider.overrideWith(
        (ref) async => journeysRepo ?? _FakeJourneysRepository(),
      ),
    ],
    child: const BeekeepingitApp(),
  );
}

Future<void> _openAddActivityForm(
  WidgetTester tester, {
  _FakeActivitiesRepository? repo,
  _FakeJourneysRepository? journeysRepo,
  Apiary apiary = _apiary,
  bool portuguese = false,
}) async {
  await tester.pumpWidget(
    _buildApp(
      repo: repo ?? _FakeActivitiesRepository(),
      journeysRepo: journeysRepo,
      apiary: apiary,
      portuguese: portuguese,
    ),
  );
  await tester.pumpAndSettle();
  // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
  // tab before interacting with the apiaries list.
  await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('apiary-a1')));
  await tester.pumpAndSettle();
  // Add-activity now lives behind the single "Actions" speed dial (#347) —
  // expand it before tapping the revealed option.
  await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('apiary-detail-add-activity-button')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'the apiary detail page has an add-activity entry point (#39, FR-AC-2)',
    (tester) async {
      await tester.pumpWidget(_buildApp(repo: _FakeActivitiesRepository()));
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();

      // The add-activity entry point is one of the "Actions" speed dial's
      // scope options (#347) — revealed once the control is expanded.
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('apiary-detail-add-activity-button')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('activity-type-field')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // #629 (FR-UX-1, FR-AX-1): every field on this form floated its label,
  // including the ones the adaptive attribute list builds from private
  // helpers — so the sweep runs per activity type, not per named key.
  group('one field-label pattern (#629, FR-UX-1)', () {
    Future<void> selectType(WidgetTester tester, String type) async {
      await tester.tap(find.byKey(const Key('activity-type-field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(type).last);
      await tester.pumpAndSettle();
    }

    // Harvest is the default; the others swap the attribute list wholesale,
    // and each one has to come out of the switch label-above too.
    for (final type in const ['Harvest', 'Feeding', 'Treatment', 'Generic']) {
      testWidgets('no field paints a floating Material label — $type', (
        tester,
      ) async {
        await _openAddActivityForm(tester);
        if (type != 'Harvest') await selectType(tester, type);

        expectNoFloatingFieldLabels(tester, find.byType(AddActivityScreen));
      });
    }

    testWidgets('every label sits above its field, via LabeledField', (
      tester,
    ) async {
      await _openAddActivityForm(tester);

      for (final label in const [
        'Activity type',
        'Date',
        'Honey supers harvested',
        'Honey harvested (kg)',
        'Hives involved',
        'Lot / batch identifier',
        'Notes',
      ]) {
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
      'the fields keep the accessible name their floating labels used to '
      'give them (FR-AX-1)',
      (tester) async {
        final handle = tester.ensureSemantics();
        await _openAddActivityForm(tester);

        expectFieldAccessibleName(
          tester,
          const Key('activity-type-field'),
          'Activity type',
        );
        expectFieldAccessibleName(
          tester,
          const Key('activity-honey-kg-field'),
          'Honey harvested (kg)',
        );
        expectFieldAccessibleName(
          tester,
          const Key('activity-notes-field'),
          'Notes',
        );
        // The tappable date row had no accessible name at all while its
        // label was painted by InputDecorator; wearing the label above hands
        // it one.
        expectFieldAccessibleName(
          tester,
          const Key('activity-occurred-at-field'),
          'Date',
        );
        handle.dispose();
      },
    );

    testWidgets('a treatment\'s dropdowns keep their names too (FR-AX-1)', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _openAddActivityForm(tester);
      await selectType(tester, 'Treatment');

      expectFieldAccessibleName(
        tester,
        const Key('activity-treatment-context-field'),
        'Treatment context',
      );
      expectFieldAccessibleName(
        tester,
        const Key('activity-treatment-type-field'),
        'Treatment product',
      );
      handle.dispose();
    });
  });

  group(
    'adaptive attribute form (#39 AC: the form adapts to the selected type)',
    () {
      testWidgets('harvest shows its own fields, not feeding/treatment ones', (
        tester,
      ) async {
        await _openAddActivityForm(tester);

        // Harvest is the default selection — its fields render immediately.
        expect(
          find.byKey(const Key('activity-honey-supers-field')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('activity-honey-kg-field')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('activity-hives-involved-field')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('activity-notes-field')), findsOneWidget);
        // Feeding/treatment-only fields must NOT show.
        expect(find.byKey(const Key('activity-feed-type-field')), findsNothing);
        expect(
          find.byKey(const Key('activity-treatment-context-field')),
          findsNothing,
        );
      });

      testWidgets(
        'switching to feeding swaps in feed_type/feed_amount, drops harvest fields',
        (tester) async {
          await _openAddActivityForm(tester);

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Feeding').last);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('activity-feed-type-field')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('activity-feed-amount-field')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('activity-honey-supers-field')),
            findsNothing,
          );
          // notes and hives_involved are shared across types.
          expect(find.byKey(const Key('activity-notes-field')), findsOneWidget);
          expect(
            find.byKey(const Key('activity-hives-involved-field')),
            findsOneWidget,
          );
        },
      );

      testWidgets('switching to generic shows only the notes field', (
        tester,
      ) async {
        await _openAddActivityForm(tester);

        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Generic').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-notes-field')), findsOneWidget);
        expect(
          find.byKey(const Key('activity-honey-supers-field')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('activity-hives-involved-field')),
          findsNothing,
        );
      });

      testWidgets('treatment only shows the disease field once a disease-tied context is chosen '
          '(conditional requirement, D-19)', (tester) async {
        // Tall viewport, for the same reason as the disease-vocabulary test
        // just below: the treatment fields sit below the #46 journey section,
        // and every field now carries its label ABOVE the box (#629), which
        // costs each one another line. On the default 800x600 test viewport
        // the context dropdown falls off the bottom and its menu never opens.
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _openAddActivityForm(tester);

        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Treatment').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-disease-field')), findsNothing);

        await tester.tap(
          find.byKey(const Key('activity-treatment-context-field')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Specific disease/condition').last);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('activity-disease-field')), findsOneWidget);
      });

      group('the revealed disease field sits directly under its trigger, not '
          'after treatment-type (#637)', () {
        Future<void> revealDiseaseField(
          WidgetTester tester,
          String treatmentContextOptionText, {
          bool portuguese = false,
        }) async {
          useViewport(tester, size: const Size(1200, 2400));

          await _openAddActivityForm(tester, portuguese: portuguese);

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.text(portuguese ? 'Tratamento' : 'Treatment').last,
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('activity-disease-field')), findsNothing);

          await tester.tap(
            find.byKey(const Key('activity-treatment-context-field')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(treatmentContextOptionText).last);
          await tester.pumpAndSettle();
        }

        testWidgets(
          'via "Specific disease/condition" (context → disease → product)',
          (tester) async {
            await revealDiseaseField(tester, 'Specific disease/condition');

            expectRevealedDirectlyBelow(
              tester,
              revealed: find.byKey(const Key('activity-disease-field')),
              trigger: find.byKey(
                const Key('activity-treatment-context-field'),
              ),
              notBetween: [
                find.byKey(const Key('activity-treatment-type-field')),
                find.byKey(const Key('activity-hives-involved-field')),
                find.byKey(const Key('activity-notes-field')),
              ],
              reason:
                  'the disease field must render directly below the '
                  'treatment-context dropdown that reveals it, not below '
                  'treatment-type (#637)',
            );
          },
        );

        testWidgets('via "Detection only (no treatment yet)" — the second '
            'requiresDisease trigger', (tester) async {
          await revealDiseaseField(tester, 'Detection only (no treatment yet)');

          expectRevealedDirectlyBelow(
            tester,
            revealed: find.byKey(const Key('activity-disease-field')),
            trigger: find.byKey(const Key('activity-treatment-context-field')),
            notBetween: [
              find.byKey(const Key('activity-treatment-type-field')),
              find.byKey(const Key('activity-hives-involved-field')),
              find.byKey(const Key('activity-notes-field')),
            ],
            reason:
                'the disease field must render directly below the '
                'treatment-context dropdown for the detection-only '
                'trigger too — requiresDisease has two triggering values '
                'and the AC must hold for both (#637)',
          );
        });

        testWidgets(
          'holds with Portuguese labels too (not accidentally coupled to '
          'label width)',
          (tester) async {
            await revealDiseaseField(
              tester,
              'Doença/condição específica',
              portuguese: true,
            );

            expectRevealedDirectlyBelow(
              tester,
              revealed: find.byKey(const Key('activity-disease-field')),
              trigger: find.byKey(
                const Key('activity-treatment-context-field'),
              ),
              notBetween: [
                find.byKey(const Key('activity-treatment-type-field')),
                find.byKey(const Key('activity-hives-involved-field')),
                find.byKey(const Key('activity-notes-field')),
              ],
              reason:
                  'the ordering must hold in Portuguese too — "Contexto do '
                  'tratamento" / "Doença/condição específica" / "Produto '
                  'de tratamento" / "Doença / condição" (#637)',
            );
          },
        );
      });

      testWidgets(
        'the disease field is a dropdown populated from the DGAV-DDO-informed '
        'candidate vocabulary, not free text (#291)',
        (tester) async {
          // Tall viewport: the #46 journey-attachment section pushes the
          // treatment fields further down than the default 800x600 test
          // viewport shows, so tapping the disease field directly needs the
          // room. (Save needs no such help since #357 pinned it outside the
          // scroll view — only in-form controls still scroll.)
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await _openAddActivityForm(tester);

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Treatment').last);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('activity-treatment-context-field')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Specific disease/condition').last);
          await tester.pumpAndSettle();

          final diseaseField = find.byKey(const Key('activity-disease-field'));
          await tester.ensureVisible(diseaseField);
          await tester.pumpAndSettle();
          await tester.tap(diseaseField);
          await tester.pumpAndSettle();

          // #625 (NFR-I18N-1): the options render in the active language —
          // the stored values ('Varroose', 'Loque americana') are keys, not
          // display text, and must not leak into an English UI.
          expect(find.text('Varroosis').last, findsOneWidget);
          expect(find.text('American foulbrood').last, findsOneWidget);
          expect(find.text('Varroose'), findsNothing);
          expect(find.text('Loque americana'), findsNothing);
          expect(find.text('Outro'), findsNothing);
          expect(find.text('Other').last, findsOneWidget);
        },
      );

      testWidgets(
        'harvest shows an optional lot/batch identifier field (#292)',
        (tester) async {
          await _openAddActivityForm(tester);

          expect(
            find.byKey(const Key('activity-lot-batch-field')),
            findsOneWidget,
          );
        },
      );
    },
  );

  group('create-mode hives_involved prefill (#424, EPIC-17, FR-AC-2)', () {
    testWidgets(
      'prefills the shared hives_involved field with the apiary\'s current '
      'hive count, across every type that carries it',
      (tester) async {
        // The fixture apiary has hiveCount 4.
        await _openAddActivityForm(tester);

        // Harvest (the default type) — prefilled from the apiary.
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-hives-involved-field')),
              )
              .controller!
              .text,
          '4',
        );

        // The field is shared, so switching type keeps the prefilled value
        // (feeding/treatment carry the same hives_involved field).
        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Feeding').last);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-hives-involved-field')),
              )
              .controller!
              .text,
          '4',
        );
      },
    );

    testWidgets(
      'the prefilled value is editable and the user\'s override is what saves',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        // Prefilled to the apiary's hive count...
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-hives-involved-field')),
              )
              .controller!
              .text,
          '4',
        );

        // ...but the user overrides it, and the override is what is saved.
        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-hives-involved-field')),
          '9',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(repo.created.single.attributes['hives_involved'], 9);
      },
    );

    testWidgets(
      'saving from the apiary-detail entry point still lands on that apiary '
      '(the default returnLocation, #634)',
      (tester) async {
        // #634 gave AddActivityScreen an optional returnLocation so the
        // Activities tab's own quick-add can send the user back to
        // /activities. This pins the DEFAULT the apiaries branch relies on.
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.ensureVisible(saveButton);
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(
          GoRouter.of(tester.element(find.byType(AppShell))).state.uri
              .toString(),
          '/apiaries/a1',
        );
      },
    );

    testWidgets(
      'an apiary with 0/unknown hives leaves the field empty, not "0"',
      (tester) async {
        await _openAddActivityForm(
          tester,
          apiary: const Apiary(id: 'a1', name: 'Monte Alto', hiveCount: 0),
        );

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-hives-involved-field')),
              )
              .controller!
              .text,
          isEmpty,
        );
      },
    );

    testWidgets('a failing apiary lookup leaves the field empty and the form usable, '
        'never blocking or crashing', (tester) async {
      await tester.pumpWidget(
        _buildApp(
          repo: _FakeActivitiesRepository(),
          apiariesRepo: _FakeApiariesRepository(_apiary, throwOnGetById: true),
        ),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      // The form rendered and is usable; the prefill just no-op'd.
      expect(find.byKey(const Key('activity-type-field')), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('activity-hives-involved-field')),
            )
            .controller!
            .text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a since-deleted apiary (getById returns null) leaves the field empty, '
        'no crash', (tester) async {
      await tester.pumpWidget(
        _buildApp(
          repo: _FakeActivitiesRepository(),
          apiariesRepo: _FakeApiariesRepository(null),
        ),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('activity-type-field')), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('activity-hives-involved-field')),
            )
            .controller!
            .text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('required-field validation before save (#39 AC)', () {
    testWidgets(
      'saving a harvest without the required honey_supers is genuinely blocked '
      '(Form.validate() returns false), nothing is created, no navigation',
      (tester) async {
        // Tall viewport so the fields this test drives are laid out without
        // scrolling. Save itself no longer needs any help: it lives in a
        // pinned action bar outside the scroll view (#357), so a tap always
        // lands on it and runs _save() — the original version of this test
        // tapped an off-screen button (viewport 800x600, button at y=671),
        // so _save() never ran and the assertion was a false positive
        // against a cosmetic error string.
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        // Before submission, no validation error is shown (validators only
        // run on validate()/user interaction — this proves the "This field is
        // required" assertion below can't be a pre-existing cosmetic string).
        expect(find.text('This field is required.'), findsNothing);

        // Harvest is already selected; honey_supers (required) is left empty.
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Genuinely blocked: nothing queued, the form did NOT navigate away
        // (Save button still present), and the required-field error now shows.
        expect(repo.created, isEmpty);
        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        expect(find.text('This field is required.'), findsOneWidget);
      },
    );

    testWidgets(
      'a required dropdown (feeding feed_type) left unselected also blocks save',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        // Switch to feeding — feed_type + feed_amount are both required and
        // both left empty.
        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Feeding').last);
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, isEmpty);
        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        // At least one required-field error is shown (feed_type/feed_amount).
        expect(find.text('This field is required.'), findsWidgets);
      },
    );

    testWidgets('a valid harvest saves successfully with the typed attributes', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.apiaryId, 'a1');
      expect(repo.created.single.type, 'harvest');
      expect(repo.created.single.attributes['honey_supers'], 4);
      // Navigated away.
      expect(find.byKey(const Key('activity-save-button')), findsNothing);
    });

    testWidgets(
      'a failing create() keeps the form open and shows an error, not an indefinite spinner',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(throwOnCreate: true);
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.tap(find.byKey(const Key('activity-save-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.textContaining('Could not save the activity'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a detection-only treatment saves successfully with NO treatment_type '
      'selected (#291 AC: a detection can be logged with no treatment applied yet)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Treatment').last);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('activity-treatment-context-field')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Detection only (no treatment yet)').last);
        await tester.pumpAndSettle();

        // treatment_type is deliberately left unselected — only the disease
        // is chosen, proving detection-only doesn't require a treatment.
        await tester.tap(find.byKey(const Key('activity-disease-field')));
        await tester.pumpAndSettle();
        // Picked by its ENGLISH label (#625) — the stored value asserted
        // below is still the Portuguese wire value.
        await tester.tap(find.text('Varroosis').last);
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(repo.created.single.type, 'treatment');
        expect(
          repo.created.single.attributes['treatment_context'],
          'detection_only',
        );
        expect(repo.created.single.attributes['disease'], 'Varroose');
        expect(
          repo.created.single.attributes.containsKey('treatment_type'),
          isFalse,
        );
        // Navigated away (i.e. genuinely saved, not blocked by validation).
        expect(find.byKey(const Key('activity-save-button')), findsNothing);
      },
    );

    testWidgets(
      'a harvest with an optional lot_batch identifier saves it (#292)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-lot-batch-field')),
          '2026-07-A1',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(repo.created.single.attributes['lot_batch'], '2026-07-A1');
      },
    );

    testWidgets(
      'a harvest with lot_batch left empty saves without it (optional, #292)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(
          repo.created.single.attributes.containsKey('lot_batch'),
          isFalse,
        );
      },
    );
  });

  // --- Edit (#40, FR-AC-3) ---

  const existingHarvest = Activity(
    id: 'act1',
    apiaryId: 'a1',
    type: 'harvest',
    occurredAt: '2026-06-01',
    attributes: {'honey_supers': 5, 'honey_kg': 15.0, 'hives_involved': 3},
  );

  /// Navigates straight to the edit route (there is no list screen yet to
  /// tap into, #42/#43's scope) via the router itself — mirrors
  /// apiary_map_screen_test.dart's own `GoRouter.of(tester.element(find
  /// .byType(AppShell)))` pattern for asserting/driving navigation directly.
  Future<void> goToEditForm(
    WidgetTester tester,
    _FakeActivitiesRepository repo, {
    _FakeJourneysRepository? journeysRepo,
  }) async {
    await tester.pumpWidget(_buildApp(repo: repo, journeysRepo: journeysRepo));
    await tester.pumpAndSettle();
    final router = GoRouter.of(tester.element(find.byType(AppShell)));
    router.go('/apiaries/a1/activities/act1/edit');
    await tester.pumpAndSettle();
  }

  // --- Journey picker (#46, FR-JO-1, D-21) ---

  const openJourney = Journey(
    id: 'j1',
    name: 'Spring Harvest Round',
    mainActivityType: 'harvest',
    status: journeyStatusOpen,
  );
  const otherOpenJourney = Journey(
    id: 'j2',
    name: 'Second Harvest Round',
    mainActivityType: 'harvest',
    status: journeyStatusOpen,
  );
  const closedJourney = Journey(
    id: 'j3',
    name: 'Last Season',
    mainActivityType: 'harvest',
    status: journeyStatusClosed,
  );

  group('notes and lot limits count characters (#1002)', () {
    for (final unit in ['ã', '🐝']) {
      testWidgets('exactly the limit of $unit saves', (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = _FakeActivitiesRepository();
        await _openAddActivityForm(tester, repo: repo);
        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-lot-batch-field')),
          unit * 100,
        );
        await tester.enterText(
          find.byKey(const Key('activity-notes-field')),
          unit * 10000,
        );
        await tester.tap(find.byKey(const Key('activity-save-button')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created.single.attributes['lot_batch'], unit * 100);
        expect(repo.created.single.attributes['notes'], unit * 10000);
      });
    }

    for (final (key, limit) in [
      ('activity-lot-batch-field', 100),
      ('activity-notes-field', 10000),
    ]) {
      testWidgets('one over in $key is not saved and says why', (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final repo = _FakeActivitiesRepository();
        await _openAddActivityForm(tester, repo: repo);
        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        // Set directly: typing is already stopped at the limit.
        tester
                .widget<EditableText>(
                  find.descendant(
                    of: find.byKey(Key(key)),
                    matching: find.byType(EditableText),
                  ),
                )
                .controller
                .text =
            '🐝' * (limit + 1);
        await tester.tap(find.byKey(const Key('activity-save-button')));
        await tester.pumpAndSettle();

        expect(repo.created, isEmpty);
        expect(find.text('This text is too long.'), findsOneWidget);
      });
    }
  });

  group('journey picker (#46, FR-JO-1, D-21)', () {
    testWidgets('auto-match HIT: a matching open journey is pre-filled and saved '
        'as journey_id', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository(matches: [openJourney]);
      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(
        _buildApp(repo: repo, journeysRepo: journeysRepo),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('activity-journey-attachment-name')),
        findsOneWidget,
      );
      expect(find.text('Spring Harvest Round'), findsOneWidget);

      // On a small phone with the text enlarged, its words stay whole.
      tester.view.physicalSize = const Size(360, 2400);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      await tester.pumpAndSettle();
      final words = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(const Key('activity-journey-attachment-name')),
          matching: find.byType(RichText),
        ),
      );
      expect(
        words.size.width,
        greaterThanOrEqualTo(
          words.getMinIntrinsicWidth(double.infinity).floor(),
        ),
      );
      tester.view.physicalSize = const Size(1200, 2400);
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.journeyId, 'j1');
    });

    testWidgets('auto-match MISS: no matching journey -> no journey attached, '
        'journey_id is null on save', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('activity-journey-attachment-name')),
        findsOneWidget,
      );
      // The default fixture (no journeysRepo override) has no candidates.
      expect(
        find.byKey(const Key('activity-journey-remove-button')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.journeyId, isNull);
    });

    testWidgets(
      'deselect: removing the auto-selected journey saves journey_id as null',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository(matches: [openJourney]);
        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(
          _buildApp(repo: repo, journeysRepo: journeysRepo),
        );
        await tester.pumpAndSettle();
        // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
        // tab before interacting with the apiaries list.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('activity-journey-remove-button')),
        );
        await tester.pumpAndSettle();

        expect(find.text('No journey attached'), findsOneWidget);
        expect(
          find.byKey(const Key('activity-journey-remove-button')),
          findsNothing,
        );

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, hasLength(1));
        expect(repo.created.single.journeyId, isNull);
      },
    );

    testWidgets('switch: picking a different matching open journey from the picker '
        'replaces the auto-selected one', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository(
        matches: [openJourney, otherOpenJourney],
      );
      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(
        _buildApp(repo: repo, journeysRepo: journeysRepo),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      // Initially auto-selected to the first match.
      expect(find.text('Spring Harvest Round'), findsOneWidget);

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('journey-picker-option-j1')), findsOneWidget);
      expect(find.byKey(const Key('journey-picker-option-j2')), findsOneWidget);

      await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
      await tester.pumpAndSettle();

      expect(find.text('Second Harvest Round'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.journeyId, 'j2');
    });

    testWidgets(
      'unplanned journeys (#440, D-31): hidden by default, revealed by the '
      '"show unplanned" toggle; picking one attaches it AND grows its plan '
      'with the current apiary on save',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // No planned matches at all (auto-match miss), but one open,
        // type-matching journey that did NOT plan this apiary.
        final journeysRepo = _FakeJourneysRepository(
          unplannedMatches: [otherOpenJourney],
        );
        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(
          _buildApp(repo: repo, journeysRepo: journeysRepo),
        );
        await tester.pumpAndSettle();
        // The app now lands on Tasks (D-29, #437) — switch to the Apiaries
        // tab before opening an apiary.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        // Auto-match miss: nothing attached by default.
        expect(find.text('No journey attached'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();

        // The unplanned journey is hidden until its own toggle is on.
        expect(find.byKey(const Key('journey-picker-option-j2')), findsNothing);
        expect(
          find.byKey(const Key('journey-picker-show-unplanned-toggle')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('journey-picker-show-unplanned-toggle')),
        );
        await tester.pumpAndSettle();

        // The revealed row carries the D-31 disclosure badge (a11y: picking
        // it also adds the apiary to the plan) — a planned match never does.
        expect(find.text('Adds apiary'), findsOneWidget);

        await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
        await tester.pumpAndSettle();

        expect(find.text('Second Harvest Round'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        // Activity attached to the journey (D-21)...
        expect(repo.created, hasLength(1));
        expect(repo.created.single.journeyId, 'j2');
        // ...AND the current apiary was added to that journey's plan (D-31).
        expect(journeysRepo.addedPlanApiaries, hasLength(1));
        expect(journeysRepo.addedPlanApiaries.single.journeyId, 'j2');
        expect(journeysRepo.addedPlanApiaries.single.apiaryId, 'a1');
      },
    );

    testWidgets(
      'picking an ordinary planned match does NOT grow the plan (#440, '
      'D-31: plan-growth is scoped to the relaxed "unplanned" pick)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository(matches: [openJourney]);
        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(
          _buildApp(repo: repo, journeysRepo: journeysRepo),
        );
        await tester.pumpAndSettle();
        // The app now lands on Tasks (D-29, #437) — switch to the Apiaries
        // tab before opening an apiary.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        // Auto-selected planned match.
        expect(find.text('Spring Harvest Round'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created.single.journeyId, 'j1');
        expect(journeysRepo.addedPlanApiaries, isEmpty);
      },
    );

    testWidgets(
      'plan-grow failure aborts BEFORE the activity is written (#440, D-31 '
      'ordering): no duplicate-activity hazard, no visited-without-planned '
      'state',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository(
          unplannedMatches: [otherOpenJourney],
          throwOnAddApiaryToPlan: true,
        );
        final repo = _FakeActivitiesRepository();
        await tester.pumpWidget(
          _buildApp(repo: repo, journeysRepo: journeysRepo),
        );
        await tester.pumpAndSettle();
        // The app now lands on Tasks (D-29, #437) — switch to the Apiaries
        // tab before opening an apiary.
        await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('apiary-a1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('apiary-detail-add-activity-button')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('journey-picker-show-unplanned-toggle')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        // The plan-grow threw first, so NO activity was ever created (a retry
        // can't produce a duplicate) and no plan row was recorded — the form
        // stays open on the error rather than navigating away.
        expect(repo.created, isEmpty);
        expect(journeysRepo.addedPlanApiaries, isEmpty);
        expect(saveButton, findsOneWidget);
      },
    );

    testWidgets('closed journeys are hidden by default in the picker, revealed by '
        'the "show hidden journeys" toggle', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository(matches: [closedJourney]);
      await tester.pumpWidget(
        _buildApp(
          repo: _FakeActivitiesRepository(),
          journeysRepo: journeysRepo,
        ),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      // No open matches -> auto-match miss even though a closed one exists.
      expect(find.text('No journey attached'), findsOneWidget);

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('journey-picker-option-j3')), findsNothing);
      expect(
        find.byKey(const Key('journey-picker-show-hidden-toggle')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('journey-picker-show-hidden-toggle')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('journey-picker-option-j3')), findsOneWidget);
    });

    testWidgets('closed-journey confirm: saving against a selected closed journey '
        'shows a confirm dialog; cancel aborts the save', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository(matches: [closedJourney]);
      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(
        _buildApp(repo: repo, journeysRepo: journeysRepo),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('journey-picker-show-hidden-toggle')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('journey-picker-option-j3')));
      await tester.pumpAndSettle();

      expect(find.text('Last Season'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('activity-closed-journey-confirm-dialog')),
        findsOneWidget,
      );
      expect(repo.created, isEmpty);

      await tester.tap(
        find.byKey(const Key('activity-closed-journey-confirm-cancel')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('activity-closed-journey-confirm-dialog')),
        findsNothing,
      );
      expect(repo.created, isEmpty);
      // Canceling stays on the form, nothing saved.
      expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
    });

    testWidgets('closed-journey confirm: confirming "add anyway" saves the activity '
        'with the closed journey_id', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository(matches: [closedJourney]);
      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(
        _buildApp(repo: repo, journeysRepo: journeysRepo),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('journey-picker-show-hidden-toggle')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('journey-picker-option-j3')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('activity-closed-journey-confirm-add')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.journeyId, 'j3');
    });

    testWidgets('inline create: creating a new journey from the picker attaches it '
        'to the activity being saved', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository();
      final repo = _FakeActivitiesRepository();
      await tester.pumpWidget(
        _buildApp(repo: repo, journeysRepo: journeysRepo),
      );
      await tester.pumpAndSettle();
      // The app now lands on the Tasks tab (#427, D-29); switch to the Apiaries
      // tab before interacting with the apiaries list.
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('journey-picker-create-new-option')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('journey-quick-create-name-field')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('journey-quick-create-name-field')),
        'Brand New Journey',
      );
      await tester.tap(
        find.byKey(const Key('journey-quick-create-save-button')),
      );
      await tester.pumpAndSettle();

      // Quick-create sheet closed, back on the activity form, showing the
      // just-created journey attached (name known immediately, before the
      // (fake, static) matches list would ever reflect it).
      expect(find.text('Brand New Journey'), findsOneWidget);
      expect(journeysRepo.created, hasLength(1));
      expect(journeysRepo.created.single.name, 'Brand New Journey');
      expect(journeysRepo.created.single.apiaryIds, ['a1']);
      expect(journeysRepo.created.single.mainActivityType, 'harvest');

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.created, hasLength(1));
      expect(repo.created.single.journeyId, 'new-journey-0');
    });

    testWidgets(
      'the "Add a new journey" row uses the accent (tertiary) color, not '
      'the muted secondary color that reads as disabled (#381)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _openAddActivityForm(tester);

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();

        final scheme = AppTheme.light().colorScheme;
        final createNewOption = find.byKey(
          const Key('journey-picker-create-new-option'),
        );
        final icon = tester.widget<Icon>(
          find.descendant(
            of: createNewOption,
            matching: find.byIcon(Icons.add),
          ),
        );
        expect(icon.color, scheme.tertiary);
        expect(icon.color, isNot(scheme.secondary));

        final title = tester.widget<Text>(
          find.descendant(of: createNewOption, matching: find.byType(Text)),
        );
        expect(title.style?.color, scheme.onSurface);
        expect(title.style?.color, isNot(scheme.secondary));
      },
    );

    testWidgets(
      'inline create: the main activity type is locked to the activity being '
      'registered so a mismatched-type journey cannot be created (#343, '
      'FR-JO-4, D-21)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository();
        await _openAddActivityForm(tester, journeysRepo: journeysRepo);

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('journey-picker-create-new-option')),
        );
        await tester.pumpAndSettle();

        // The type field is present, shows the activity's own type, but is
        // locked (disabled) — the user has no way to pick a different type.
        final typeField = tester.widget<DropdownButtonFormField<String>>(
          find.byKey(
            const Key('journey-quick-create-main-activity-type-field'),
          ),
        );
        expect(
          typeField.onChanged,
          isNull,
          reason: 'the main activity type must be locked on inline create',
        );
        // Locked, but drawn like the fields around it (#909).
        final fieldBorder = Theme.of(tester.element(find.byWidget(typeField)))
            .inputDecorationTheme
            .enabledBorder;
        expect(fieldBorder, isNotNull);
        expect(typeField.decoration.disabledBorder, fieldBorder);

        // Creating the journey still works and carries the matching type.
        await tester.enterText(
          find.byKey(const Key('journey-quick-create-name-field')),
          'Matched Journey',
        );
        await tester.tap(
          find.byKey(const Key('journey-quick-create-save-button')),
        );
        await tester.pumpAndSettle();

        expect(journeysRepo.created, hasLength(1));
        expect(journeysRepo.created.single.mainActivityType, 'harvest');
      },
    );

    testWidgets('inline create: canceling the quick-create sheet leaves the '
        'attachment unchanged', (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final journeysRepo = _FakeJourneysRepository();
      await _openAddActivityForm(tester, journeysRepo: journeysRepo);

      await tester.tap(find.byKey(const Key('activity-journey-change-button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('journey-picker-create-new-option')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('journey-quick-create-cancel-button')),
      );
      await tester.pumpAndSettle();

      expect(find.text('No journey attached'), findsOneWidget);
      expect(journeysRepo.created, isEmpty);
    });

    testWidgets(
      'inline create: deselecting the pre-filled apiary still saves — the '
      'plan may be empty (D-30, #428, FR-JO-4)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository();
        await _openAddActivityForm(tester, journeysRepo: journeysRepo);

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('journey-picker-create-new-option')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('journey-quick-create-name-field')),
          'Empty-plan Journey',
        );
        // Deselect the pre-filled apiary (a1) so the plan is empty.
        await tester.tap(find.byKey(const Key('journey-apiary-option-a1')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('journey-quick-create-save-button')),
        );
        await tester.pumpAndSettle();

        // The journey is created with an empty plan; the old at-least-one
        // apiary gate no longer blocks the inline save.
        expect(journeysRepo.created, hasLength(1));
        expect(journeysRepo.created.single.name, 'Empty-plan Journey');
        expect(journeysRepo.created.single.apiaryIds, isEmpty);
      },
    );

    testWidgets(
      'inline create: a failing create() keeps the quick-create sheet open '
      'and shows an error, not an indefinite spinner',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final journeysRepo = _FakeJourneysRepository(throwOnCreate: true);
        await _openAddActivityForm(tester, journeysRepo: journeysRepo);

        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('journey-picker-create-new-option')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('journey-quick-create-name-field')),
          'Doomed Journey',
        );
        await tester.tap(
          find.byKey(const Key('journey-quick-create-save-button')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(journeysRepo.created, isEmpty);
        expect(
          find.byKey(const Key('journey-quick-create-save-button')),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.textContaining('Could not save the journey'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'switching activity type resets an explicit manual selection back to '
      'auto-select (a journey\'s main_activity_type must match, #46 AC)',
      (tester) async {
        // The fake's watchMatching ignores the activityType it's called
        // with (its own doc comment) and always returns the same canned
        // list — this test still meaningfully distinguishes "reset
        // happened" from "reset didn't happen": if the type-change reset
        // were missing, the manually-switched selection (otherOpenJourney)
        // would persist; with the reset, the attachment re-derives via
        // auto-select and lands back on the FIRST match (openJourney).
        final journeysRepo = _FakeJourneysRepository(
          matches: [openJourney, otherOpenJourney],
        );
        await _openAddActivityForm(tester, journeysRepo: journeysRepo);

        expect(find.text('Spring Harvest Round'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
        await tester.pumpAndSettle();
        expect(find.text('Second Harvest Round'), findsOneWidget);

        await tester.tap(find.byKey(const Key('activity-type-field')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Generic').last);
        await tester.pumpAndSettle();

        expect(find.text('Second Harvest Round'), findsNothing);
        expect(find.text('Spring Harvest Round'), findsOneWidget);
      },
    );

    group('prefill from journey defaults (#386)', () {
      testWidgets(
        'auto-select: an auto-selected journey\'s defaults fill empty '
        'attribute fields',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final treatmentJourney = const Journey(
            id: 'jt1',
            name: 'Spring Treatment',
            mainActivityType: 'treatment',
            status: journeyStatusOpen,
            defaultAttributes: {
              'treatment_context': 'disease_specific',
              'treatment_type': 'Apivar/amitraz',
              'disease': 'Varroose',
            },
          );
          final journeysRepo = _FakeJourneysRepository(
            matches: [treatmentJourney],
          );
          await _openAddActivityForm(tester, journeysRepo: journeysRepo);

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Treatment').last);
          await tester.pumpAndSettle();

          expect(find.text('Specific disease/condition'), findsOneWidget);
          expect(find.text('Apivar/amitraz'), findsOneWidget);
          // Prefilled from the journey's stored 'Varroose', rendered in
          // English (#625).
          expect(find.text('Varroosis'), findsOneWidget);
        },
      );

      testWidgets(
        'a field the user already set is NOT overwritten by a subsequent '
        'pick (non-clobber rule)',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeyWithDefaults = const Journey(
            id: 'jd1',
            name: 'Batch Journey',
            mainActivityType: 'harvest',
            status: journeyStatusOpen,
            defaultAttributes: {'lot_batch': 'LOTE-2026-07'},
          );
          final journeysRepo = _FakeJourneysRepository(
            matches: [journeyWithDefaults],
          );
          await _openAddActivityForm(tester, journeysRepo: journeysRepo);

          // Auto-select already prefilled lot_batch from the default — the
          // user now types over it explicitly.
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const Key('activity-lot-batch-field')),
                )
                .controller!
                .text,
            'LOTE-2026-07',
          );
          await tester.enterText(
            find.byKey(const Key('activity-lot-batch-field')),
            'USER-ENTERED',
          );
          await tester.pumpAndSettle();

          // Explicitly re-pick the SAME journey via the picker — exercises
          // the explicit-pick prefill trigger, not just auto-select.
          await tester.tap(
            find.byKey(const Key('activity-journey-change-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('journey-picker-option-jd1')));
          await tester.pumpAndSettle();

          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const Key('activity-lot-batch-field')),
                )
                .controller!
                .text,
            'USER-ENTERED',
            reason: 'a non-empty field must never be clobbered by a default',
          );
        },
      );

      testWidgets(
        'inline create: the quick-created journey\'s defaults prefill '
        'immediately, without waiting for the live query',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          // Empty matches: journeysById stays empty too (built from `matches`
          // at construction, _FakeJourneysRepository's own doc comment) — a
          // getById(newlyCreatedId) call would return null, proving the
          // prefill can't be coming from a re-read of the store; it must be
          // the quick-create sheet's own returned record.
          final journeysRepo = _FakeJourneysRepository();
          await _openAddActivityForm(tester, journeysRepo: journeysRepo);

          await tester.tap(
            find.byKey(const Key('activity-journey-change-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('journey-picker-create-new-option')),
          );
          await tester.pumpAndSettle();

          await tester.enterText(
            find.byKey(const Key('journey-quick-create-name-field')),
            'Fresh Harvest Journey',
          );
          await tester.enterText(
            find.byKey(const Key('journey-default-lot-batch-field')),
            'NEWLOT-01',
          );
          await tester.tap(
            find.byKey(const Key('journey-quick-create-save-button')),
          );
          await tester.pumpAndSettle();

          expect(journeysRepo.created.single.defaultAttributes, {
            'lot_batch': 'NEWLOT-01',
          });
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const Key('activity-lot-batch-field')),
                )
                .controller!
                .text,
            'NEWLOT-01',
          );
        },
      );

      testWidgets('the occurred_at date is untouched by a prefill', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // InputDecoration renders its OWN label as a Text descendant too
        // (alongside the actual date value), so this filters it out by
        // content rather than assuming a fixed widget count/order.
        String? dateText() {
          final l10n = AppLocalizations.of(
            tester.element(find.byKey(const Key('activity-occurred-at-field'))),
          );
          return tester
              .widgetList<Text>(
                find.descendant(
                  of: find.byKey(const Key('activity-occurred-at-field')),
                  matching: find.byType(Text),
                ),
              )
              .map((t) => t.data)
              .firstWhere(
                (d) => d != null && d != l10n.activityOccurredAtLabel,
              );
        }

        final journeyWithDefaults = const Journey(
          id: 'jd1',
          name: 'Batch Journey',
          mainActivityType: 'harvest',
          status: journeyStatusOpen,
          defaultAttributes: {'lot_batch': 'LOTE-2026-07'},
        );
        final journeysRepo = _FakeJourneysRepository(
          matches: [journeyWithDefaults],
        );
        await _openAddActivityForm(tester, journeysRepo: journeysRepo);
        final beforeDate = dateText();

        // Trigger the explicit-pick prefill path (re-picking the SAME
        // auto-matched journey) within this SAME session/build — #386's
        // prefill runs here.
        await tester.tap(
          find.byKey(const Key('activity-journey-change-button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('journey-picker-option-jd1')));
        await tester.pumpAndSettle();
        final afterDate = dateText();

        expect(afterDate, beforeDate);
      });

      testWidgets(
        'switching activity type then back re-runs prefill for the new '
        'match',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeyWithDefaults = const Journey(
            id: 'jd1',
            name: 'Batch Journey',
            mainActivityType: 'harvest',
            status: journeyStatusOpen,
            defaultAttributes: {'lot_batch': 'LOTE-2026-07'},
          );
          final journeysRepo = _FakeJourneysRepository(
            matches: [journeyWithDefaults],
          );
          await _openAddActivityForm(tester, journeysRepo: journeysRepo);

          // Auto-select already prefilled lot_batch — clear it, to prove
          // the NEXT prefill (after the round trip below) is a fresh run,
          // not a leftover value.
          await tester.enterText(
            find.byKey(const Key('activity-lot-batch-field')),
            '',
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Feeding').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Honey harvest').last);
          await tester.pumpAndSettle();

          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const Key('activity-lot-batch-field')),
                )
                .controller!
                .text,
            'LOTE-2026-07',
          );
        },
      );
    });
  });

  group('edit mode (#40, FR-AC-3)', () {
    testWidgets(
      'pre-fills the form with the activity\'s current type/date/attributes',
      (tester) async {
        final repo = _FakeActivitiesRepository(existing: existingHarvest);
        await goToEditForm(tester, repo);

        expect(find.byKey(const Key('activity-type-field')), findsOneWidget);
        expect(find.text('Honey harvest'), findsOneWidget);
        final honeySupersField = tester.widget<TextFormField>(
          find.byKey(const Key('activity-honey-supers-field')),
        );
        expect(honeySupersField.controller!.text, '5');
        final honeyKgField = tester.widget<TextFormField>(
          find.byKey(const Key('activity-honey-kg-field')),
        );
        expect(honeyKgField.controller!.text, '15');
        // #424 regression: edit mode loads the activity's OWN stored
        // hives_involved (3), never the apiary's hive count (the fixture's 4)
        // — the create-mode prefill must not leak into the edit path.
        final hivesField = tester.widget<TextFormField>(
          find.byKey(const Key('activity-hives-involved-field')),
        );
        expect(hivesField.controller!.text, '3');
        // A delete affordance is present in edit mode.
        expect(find.byKey(const Key('activity-delete-button')), findsOneWidget);
      },
    );

    testWidgets(
      'editing a Treatment whose stored disease is outside the curated vocab '
      'renders without crashing and shows the legacy value (#306 review)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // A Treatment created while `disease` was still free text (before
        // #291 narrowed it to a vocab) — or synced from an older client —
        // whose stored disease isn't in diseaseConditions.
        const legacyTreatment = Activity(
          id: 'act1',
          apiaryId: 'a1',
          type: 'treatment',
          occurredAt: '2026-06-01',
          attributes: {
            'treatment_context': 'disease_specific',
            'treatment_type': 'Apivar/amitraz',
            'disease': 'Some unusual finding',
          },
        );
        final repo = _FakeActivitiesRepository(existing: legacyTreatment);
        await goToEditForm(tester, repo);

        // The disease dropdown renders (no DropdownButtonFormField
        // initialValue-must-be-in-items assertion crash) and the stored
        // out-of-vocab value is visible/kept, not silently dropped.
        expect(find.byKey(const Key('activity-disease-field')), findsOneWidget);
        expect(find.text('Some unusual finding'), findsOneWidget);
      },
    );

    testWidgets(
      'clearing the required honey_supers on edit genuinely blocks save '
      '(same wired validators as #39, not a cosmetic errorText)',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(existing: existingHarvest);
        await goToEditForm(tester, repo);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.updated, isEmpty);
        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        expect(find.text('This field is required.'), findsOneWidget);
      },
    );

    testWidgets(
      'a valid edit calls update(), not create(), with the new values',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(existing: existingHarvest);
        await goToEditForm(tester, repo);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '9',
        );
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.created, isEmpty);
        expect(repo.updated, hasLength(1));
        expect(repo.updated.single.id, 'act1');
        expect(repo.updated.single.attributes['honey_supers'], 9);
        // Navigated away.
        expect(find.byKey(const Key('activity-save-button')), findsNothing);
      },
    );

    testWidgets('no form when the record cannot be read, and Try again '
        'loads it (#1077)', (tester) async {
      final repo = _FakeActivitiesRepository(throwOnGetById: true);
      await goToEditForm(tester, repo);

      expect(find.byKey(const Key('activity-save-button')), findsNothing);
      expect(find.byKey(const Key('activity-save-button')), findsNothing);

      repo.throwOnGetById = false;
      await tester.tap(find.byKey(const Key('load-error-retry')));
      await tester.pumpAndSettle();

      expect(find.text('Could not load the activity.'), findsNothing);
    });

    testWidgets('no form for a record that is not on this device (#1077)', (
      tester,
    ) async {
      final repo = _FakeActivitiesRepository();
      await goToEditForm(tester, repo);

      expect(
        find.text(
          'This record is not on this device. It may not have synced yet.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('activity-save-button')), findsNothing);
      expect(find.byKey(const Key('activity-save-button')), findsNothing);
    });

    testWidgets(
      'a failing load resets busy and shows an error, not an indefinite spinner',
      (tester) async {
        final repo = _FakeActivitiesRepository(throwOnGetById: true);
        await goToEditForm(tester, repo);

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.textContaining('Could not load the activity'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a failing update() keeps the form open and shows an error, not an indefinite spinner',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(
          existing: existingHarvest,
          throwOnUpdate: true,
        );
        await goToEditForm(tester, repo);

        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.textContaining('Could not save the activity'),
          findsOneWidget,
        );
      },
    );

    group('journey attachment on edit (#387)', () {
      const existingHarvestWithJourney = Activity(
        id: 'act1',
        apiaryId: 'a1',
        type: 'harvest',
        occurredAt: '2026-06-01',
        attributes: {'honey_supers': 5},
        journeyId: 'j1',
      );

      testWidgets('an Error looking up the journey name does not block the '
          'form (#1077)', (tester) async {
        final journeysRepo = _FakeJourneysRepository(matches: [openJourney])
          ..getByIdFailure = StateError('boom');
        await goToEditForm(
          tester,
          _FakeActivitiesRepository(existing: existingHarvestWithJourney),
          journeysRepo: journeysRepo,
        );

        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
        expect(find.byKey(const Key('load-error-retry')), findsNothing);
      });

      testWidgets('a journey that cannot be read at save shows the save error '
          'and writes nothing (#1077)', (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final journeysRepo = _FakeJourneysRepository(matches: [openJourney]);
        final repo = _FakeActivitiesRepository(
          existing: existingHarvestWithJourney,
        );
        await goToEditForm(tester, repo, journeysRepo: journeysRepo);

        journeysRepo.getByIdFailure = Exception('boom');
        await tester.tap(find.byKey(const Key('activity-save-button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Could not save the activity'),
          findsOneWidget,
        );
        expect(repo.updated, isEmpty);
      });

      testWidgets(
        'renders the stored journey — NOT an auto-match — even when a '
        'DIFFERENT journey would otherwise be the auto-selected candidate',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [otherOpenJourney], // deliberately NOT the stored journey
            journeysById: {'j1': openJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          expect(find.text('Spring Harvest Round'), findsOneWidget);
          expect(find.text('Second Harvest Round'), findsNothing);
        },
      );

      testWidgets(
        'picking a different journey shows the relink confirm dialog at '
        'save time; cancel keeps the original link untouched',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney, otherOpenJourney],
            journeysById: {'j1': openJourney, 'j2': otherOpenJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          await tester.tap(
            find.byKey(const Key('activity-journey-change-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
          await tester.pumpAndSettle();
          expect(find.text('Second Harvest Round'), findsOneWidget);

          final saveButton = find.byKey(const Key('activity-save-button'));
          await tester.pumpAndSettle();
          await tester.tap(saveButton);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('activity-journey-relink-confirm-dialog')),
            findsOneWidget,
          );
          expect(repo.updated, isEmpty);

          await tester.tap(
            find.byKey(const Key('activity-journey-relink-confirm-cancel')),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('activity-journey-relink-confirm-dialog')),
            findsNothing,
          );
          expect(repo.updated, isEmpty);
        },
      );

      testWidgets(
        'confirming a relink calls update() with the new journey_id',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney, otherOpenJourney],
            journeysById: {'j1': openJourney, 'j2': otherOpenJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          await tester.tap(
            find.byKey(const Key('activity-journey-change-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('journey-picker-option-j2')));
          await tester.pumpAndSettle();

          final saveButton = find.byKey(const Key('activity-save-button'));
          await tester.pumpAndSettle();
          await tester.tap(saveButton);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('activity-journey-relink-confirm-confirm')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 100));

          expect(repo.updated, hasLength(1));
          expect(repo.updated.single.journeyId, 'j2');
        },
      );

      testWidgets(
        'removing the journey attachment on edit shows the relink dialog '
        '(journey -> no journey) and saves journey_id as null',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney],
            journeysById: {'j1': openJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          await tester.tap(
            find.byKey(const Key('activity-journey-remove-button')),
          );
          await tester.pumpAndSettle();
          expect(find.text('No journey attached'), findsOneWidget);

          final saveButton = find.byKey(const Key('activity-save-button'));
          await tester.pumpAndSettle();
          await tester.tap(saveButton);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('activity-journey-relink-confirm-dialog')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('activity-journey-relink-confirm-confirm')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 100));

          expect(repo.updated, hasLength(1));
          expect(repo.updated.single.journeyId, isNull);
        },
      );

      testWidgets(
        're-linking to a closed journey on edit shows the closed-journey '
        'confirm dialog',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney, closedJourney],
            journeysById: {'j1': openJourney, 'j3': closedJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          await tester.tap(
            find.byKey(const Key('activity-journey-change-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('journey-picker-show-hidden-toggle')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('journey-picker-option-j3')));
          await tester.pumpAndSettle();

          final saveButton = find.byKey(const Key('activity-save-button'));
          await tester.pumpAndSettle();
          await tester.tap(saveButton);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('activity-closed-journey-confirm-dialog')),
            findsOneWidget,
          );
          expect(repo.updated, isEmpty);
        },
      );

      testWidgets(
        'switching the activity type on edit detaches the stored journey '
        '(no auto-match surprises, #387 design)',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney],
            journeysById: {'j1': openJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          expect(find.text('Spring Harvest Round'), findsOneWidget);

          await tester.tap(find.byKey(const Key('activity-type-field')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Generic').last);
          await tester.pumpAndSettle();

          expect(find.text('Spring Harvest Round'), findsNothing);
          expect(find.text('No journey attached'), findsOneWidget);
        },
      );

      testWidgets(
        'saving without changing the journey attachment does not show the '
        'relink dialog',
        (tester) async {
          tester.view.physicalSize = const Size(1200, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final journeysRepo = _FakeJourneysRepository(
            matches: [openJourney],
            journeysById: {'j1': openJourney},
          );
          final repo = _FakeActivitiesRepository(
            existing: existingHarvestWithJourney,
          );
          await goToEditForm(tester, repo, journeysRepo: journeysRepo);

          final saveButton = find.byKey(const Key('activity-save-button'));
          await tester.pumpAndSettle();
          await tester.tap(saveButton);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump(const Duration(milliseconds: 100));

          expect(repo.updated, hasLength(1));
          expect(repo.updated.single.journeyId, 'j1');
        },
      );
    });
  });

  // --- Delete (#41, FR-AC-4) ---

  group('delete (#41, FR-AC-4)', () {
    testWidgets(
      'tapping delete opens a confirmation dialog; cancel is a no-op',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(existing: existingHarvest);
        await goToEditForm(tester, repo);

        final deleteButton = find.byKey(const Key('activity-delete-button'));
        await tester.pumpAndSettle();
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('activity-delete-confirm-dialog')),
          findsOneWidget,
        );
        expect(find.text('Delete activity?'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('activity-delete-confirm-cancel')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('activity-delete-confirm-dialog')),
          findsNothing,
        );
        expect(repo.deleteCalled, isFalse);
        // Cancel is a no-op: the edit form is still showing, not navigated away.
        expect(find.byKey(const Key('activity-save-button')), findsOneWidget);
      },
    );

    testWidgets('confirming delete calls delete() and navigates away', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _FakeActivitiesRepository(existing: existingHarvest);
      await goToEditForm(tester, repo);

      final deleteButton = find.byKey(const Key('activity-delete-button'));
      await tester.pumpAndSettle();
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('activity-delete-confirm-delete')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(repo.deleteCalled, isTrue);
      expect(find.byKey(const Key('activity-save-button')), findsNothing);
    });

    testWidgets(
      'a failing delete() keeps the form open and shows an error, not an indefinite spinner',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(
          existing: existingHarvest,
          throwOnDelete: true,
        );
        await goToEditForm(tester, repo);

        final deleteButton = find.byKey(const Key('activity-delete-button'));
        await tester.pumpAndSettle();
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('activity-delete-confirm-delete')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const Key('activity-delete-button')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.textContaining('Could not delete the activity'),
          findsOneWidget,
        );
      },
    );
  });

  group('DeleteActivityConfirmDialog (#41)', () {
    // Pumps just the dialog (via showDialog, matching how the real edit form
    // opens it) behind a minimal MaterialApp/l10n host — no repository/
    // PowerSync dependency, mirroring apiary_form_screen_test.dart's own
    // DeleteApiaryConfirmDialog group.
    Widget hostApp() => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: kSupportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                final confirmed = await showDialog<bool>(
                  context: context,
                  builder: (_) => const DeleteActivityConfirmDialog(),
                );
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text('result: $confirmed')));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    testWidgets('confirm pops true and dismisses the dialog', (tester) async {
      await tester.pumpWidget(hostApp());
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('activity-delete-confirm-delete')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('activity-delete-confirm-dialog')),
        findsNothing,
      );
      expect(find.text('result: true'), findsOneWidget);
    });

    testWidgets(
      'cancel pops false, dismisses the dialog, and is a no-op (#41 AC)',
      (tester) async {
        await tester.pumpWidget(hostApp());
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('activity-delete-confirm-cancel')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('activity-delete-confirm-dialog')),
          findsNothing,
        );
        expect(find.text('result: false'), findsOneWidget);
      },
    );

    testWidgets(
      'dismissing via the barrier (tap outside) is treated the same as cancel',
      (tester) async {
        await tester.pumpWidget(hostApp());
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('activity-delete-confirm-dialog')),
          findsNothing,
        );
        expect(find.text('result: null'), findsOneWidget);
      },
    );

    testWidgets('renders correctly in Portuguese (NFR-I18N-1)', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('pt'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showDialog<bool>(
                    context: context,
                    builder: (_) => const DeleteActivityConfirmDialog(),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Eliminar atividade?'), findsOneWidget);
    });
  });

  // --- Locale-aware numeric input (#623, NFR-I18N-1, FR-AC-1, FR-OF-2,
  // C-2, D-12) ---
  //
  // The regression: the numeric fields filtered keystrokes through a
  // hard-coded `RegExp(r'[0-9.]')` (and `digitsOnly` for the integer ones),
  // so in Portuguese — the only in-scope locale (C-2), whose phone keypad
  // offers ONLY a comma — `40,5` lost its comma before validation ever ran
  // and was stored as `405`. A 10x corruption of the app's headline metric,
  // silent: no error, no highlight, nothing to notice.
  group('locale-aware numeric input (#623)', () {
    /// Opens the add-activity form with the app running in [portuguese]'s
    /// language, via the real profile→`localeProvider`→`MaterialApp` chain.
    Future<void> openForm(
      WidgetTester tester,
      _FakeActivitiesRepository repo, {
      bool portuguese = false,
    }) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_buildApp(repo: repo, portuguese: portuguese));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();
    }

    Future<void> save(WidgetTester tester) async {
      final saveButton = find.byKey(const Key('activity-save-button'));
      await tester.pumpAndSettle();
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
      'pt: "40,5" kg of honey is stored as 40.5, not 405 (the #623 bug)',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openForm(tester, repo, portuguese: true);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-honey-kg-field')),
          '40,5',
        );
        await tester.pumpAndSettle();
        await save(tester);

        expect(repo.created, hasLength(1));
        expect(repo.created.single.attributes['honey_kg'], 40.5);
      },
    );

    testWidgets('en: "40.5" kg of honey still stores 40.5', (tester) async {
      final repo = _FakeActivitiesRepository();
      await openForm(tester, repo);

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      await tester.enterText(
        find.byKey(const Key('activity-honey-kg-field')),
        '40.5',
      );
      await tester.pumpAndSettle();
      await save(tester);

      expect(repo.created, hasLength(1));
      expect(repo.created.single.attributes['honey_kg'], 40.5);
    });

    testWidgets(
      'pt: the comma survives the field\'s input filter (it used to be '
      'stripped before validation could ever see it)',
      (tester) async {
        await openForm(tester, _FakeActivitiesRepository(), portuguese: true);

        await tester.enterText(
          find.byKey(const Key('activity-honey-kg-field')),
          '40,5',
        );
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-honey-kg-field')),
              )
              .controller!
              .text,
          '40,5',
        );
      },
    );

    testWidgets(
      'pt: input the locale cannot parse is REJECTED visibly and blocks the '
      'save — never silently rewritten to another number',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openForm(tester, repo, portuguese: true);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        // `1.234` in pt-PT: the dot is neither the locale's decimal
        // separator nor its grouping one (European Portuguese groups with a
        // non-breaking space — #656), and exactly three digits follow it, so
        // it could mean 1234 or 1.234 and the locale offers no tie-breaker.
        // Rejected — a 1000x guess is exactly what #623 exists to prevent.
        await tester.enterText(
          find.byKey(const Key('activity-honey-kg-field')),
          '1.234',
        );
        await tester.pumpAndSettle();
        await save(tester);

        expect(repo.created, isEmpty);
        expect(find.text('Este valor não é válido.'), findsWidgets);
      },
    );

    // --- #657: the other locale's decimal separator, where it cannot mean
    // thousands ---

    testWidgets(
      'pt: "40.5" typed with a dot is accepted as 40.5 — a lone 5 cannot be '
      'a thousands group (#657)',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openForm(tester, repo, portuguese: true);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-honey-kg-field')),
          '40.5',
        );
        await tester.pumpAndSettle();
        await save(tester);

        expect(repo.created, hasLength(1));
        expect(repo.created.single.attributes['honey_kg'], 40.5);
      },
    );

    testWidgets('en: "40,5" typed with a comma is accepted as 40.5 (#657)', (
      tester,
    ) async {
      final repo = _FakeActivitiesRepository();
      await openForm(tester, repo);

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      await tester.enterText(
        find.byKey(const Key('activity-honey-kg-field')),
        '40,5',
      );
      await tester.pumpAndSettle();
      await save(tester);

      expect(repo.created, hasLength(1));
      expect(repo.created.single.attributes['honey_kg'], 40.5);
    });

    testWidgets(
      'en: "1,234" keeps the locale reading — grouping-shaped input is not '
      'reinterpreted (#657)',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openForm(tester, repo);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '4',
        );
        await tester.enterText(
          find.byKey(const Key('activity-honey-kg-field')),
          '1,234',
        );
        await tester.pumpAndSettle();
        await save(tester);

        expect(repo.created, hasLength(1));
        expect(repo.created.single.attributes['honey_kg'], 1234.0);
      },
    );

    testWidgets(
      'pt: an integer field rejects a fractional value instead of running '
      'the digits together (digitsOnly turned "12,5" into 125)',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openForm(tester, repo, portuguese: true);

        await tester.enterText(
          find.byKey(const Key('activity-honey-supers-field')),
          '12,5',
        );
        await tester.pumpAndSettle();
        await save(tester);

        expect(repo.created, isEmpty);
        expect(find.text('Este valor não é válido.'), findsWidgets);
      },
    );

    testWidgets(
      'pt: a stored decimal round-trips into the edit form as "15,5" — text '
      'the pt field itself accepts back',
      (tester) async {
        const stored = Activity(
          id: 'act1',
          apiaryId: 'a1',
          type: 'harvest',
          occurredAt: '2026-06-01',
          attributes: {'honey_supers': 5, 'honey_kg': 15.5},
        );
        final repo = _FakeActivitiesRepository(existing: stored);
        await tester.pumpWidget(_buildApp(repo: repo, portuguese: true));
        await tester.pumpAndSettle();
        final router = GoRouter.of(tester.element(find.byType(AppShell)));
        router.go('/apiaries/a1/activities/act1/edit');
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const Key('activity-honey-kg-field')),
              )
              .controller!
              .text,
          '15,5',
        );

        // ...and saving it straight back preserves the value exactly (the
        // round-trip #623 AC 2 asks for).
        final saveButton = find.byKey(const Key('activity-save-button'));
        await tester.pumpAndSettle();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(repo.updated, hasLength(1));
        expect(repo.updated.single.attributes['honey_kg'], 15.5);
      },
    );

    testWidgets('en: a stored decimal still prefills with a full stop', (
      tester,
    ) async {
      const stored = Activity(
        id: 'act1',
        apiaryId: 'a1',
        type: 'harvest',
        occurredAt: '2026-06-01',
        attributes: {'honey_supers': 5, 'honey_kg': 15.5},
      );
      final repo = _FakeActivitiesRepository(existing: stored);
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      final router = GoRouter.of(tester.element(find.byType(AppShell)));
      router.go('/apiaries/a1/activities/act1/edit');
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const Key('activity-honey-kg-field')),
            )
            .controller!
            .text,
        '15.5',
      );
    });
  });

  _pinnedActionTests();
}

/// #357 — the actions live in a bar pinned OUTSIDE the scroll view, so they
/// are on screen at every scroll offset. The hazard here is the milder
/// sibling of #341's: this form embeds no gesture-swallowing map, but a
/// Treatment's adaptive attribute list plus the #46 journey-attachment
/// section run well past a field phone's viewport, so an action parked at
/// the end of the scrollable is a scroll-hunt in gloves rather than a thumb
/// away (FR-UX-1, FR-AX-1, D-18).
void _pinnedActionTests() {
  group('the primary action stays pinned at a short viewport '
      '(FR-UX-1, FR-AX-1, D-18, #357)', () {
    // A 400x640 phone held at arm's length in a bee suit — shorter than this
    // form's content, which is exactly the case the pinning exists for.
    const shortViewport = Size(400, 640);

    void useShortViewport(WidgetTester tester) {
      tester.view.physicalSize = shortViewport;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Future<void> openFormShort(
      WidgetTester tester,
      _FakeActivitiesRepository repo,
    ) async {
      useShortViewport(tester);
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell-tab-apiaries')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('apiary-a1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('actions-speed-dial-toggle')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('apiary-detail-add-activity-button')),
      );
      await tester.pumpAndSettle();
    }

    /// Picks [option] from the dropdown at [fieldKey]. The dropdowns are
    /// in-form controls, so they legitimately scroll — unlike the actions,
    /// which never do.
    Future<void> pickDropdown(
      WidgetTester tester,
      Key fieldKey,
      String option,
    ) async {
      final field = find.byKey(fieldKey);
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    /// Bounded pumps rather than `pumpAndSettle` after a save — mirrors this
    /// file's own convention: the post-save navigation target watches
    /// providers that never resolve in this PowerSync-less environment.
    Future<void> pumpAfterSave(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets(
      'Save is on-screen and actually creates the activity without scrolling, '
      'on the tall Treatment form',
      (tester) async {
        final repo = _FakeActivitiesRepository();
        await openFormShort(tester, repo);

        // Treatment is the longest attribute list this form renders — the
        // worst case for a trailing Save.
        await pickDropdown(
          tester,
          const Key('activity-type-field'),
          'Treatment',
        );
        await pickDropdown(
          tester,
          const Key('activity-treatment-context-field'),
          'General / preventive',
        );
        await pickDropdown(
          tester,
          const Key('activity-treatment-type-field'),
          'Oxalic acid',
        );

        // Back to the top of the form — the user re-reads the type they
        // picked before committing. `ensureVisible` is used only for in-form
        // controls, which legitimately scroll; never for the action, which
        // is the whole point of a pinned bar.
        await tester.ensureVisible(
          find.byKey(const Key('activity-type-field')),
        );
        await tester.pumpAndSettle();

        final save = find.byKey(const Key('activity-save-button'));
        expectFullyOnScreen(
          tester,
          save,
          reason: 'Save must be fully on-screen on a short viewport',
        );
        expectMinTapTarget(tester, save);
        expectHasSemanticsLabel(tester, const Key('activity-save-button'));

        await tester.tap(save);
        await pumpAfterSave(tester);

        expect(
          repo.created,
          hasLength(1),
          reason:
              'tapping the pinned Save must create the activity, not silently '
              'no-op',
        );
        expect(repo.created.single.type, 'treatment');
      },
    );

    testWidgets('Save stays on-screen mid-scroll', (tester) async {
      final repo = _FakeActivitiesRepository();
      await openFormShort(tester, repo);

      await tester.enterText(
        find.byKey(const Key('activity-honey-supers-field')),
        '4',
      );
      await tester.pump();

      // Park the form mid-scroll — a pinned action is in the same place at
      // every offset, a trailing one is not.
      await tester.drag(
        find.byKey(const Key('activity-type-field')),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();

      final save = find.byKey(const Key('activity-save-button'));
      expectFullyOnScreen(
        tester,
        save,
        reason: 'Save must stay on-screen mid-scroll',
      );
      expectMinTapTarget(tester, save);

      await tester.tap(save);
      await pumpAfterSave(tester);

      expect(repo.created, hasLength(1));
    });

    testWidgets('the edit form pins Delete alongside Save', (tester) async {
      useShortViewport(tester);
      final repo = _FakeActivitiesRepository(
        existing: const Activity(
          id: 'act1',
          apiaryId: 'a1',
          type: 'treatment',
          occurredAt: '2026-06-01',
          attributes: {},
        ),
      );
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(AppShell)))
          .go('/apiaries/a1/activities/act1/edit');
      await tester.pumpAndSettle();

      for (final key in const [
        Key('activity-save-button'),
        Key('activity-delete-button'),
      ]) {
        final finder = find.byKey(key);
        expectFullyOnScreen(
          tester,
          finder,
          reason: '$key must be pinned on-screen on a short viewport',
        );
        expectMinTapTarget(tester, finder);
      }
    });

    testWidgets(
      'the edit bar fits a short landscape body instead of overflowing and '
      'clipping Delete',
      (tester) async {
        // A handset in landscape leaves the shell body shorter than the
        // edit-mode bar's own height. A fixed-height bar in a Column would
        // hand the scroll view 0px, overflow the Column, and paint the
        // destructive Delete clipped under the navigation bar — below the
        // 44x44 floor (D-18) this very pinning is meant to protect.
        tester.view.physicalSize = const Size(740, 360);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeActivitiesRepository(
          existing: const Activity(
            id: 'act1',
            apiaryId: 'a1',
            type: 'treatment',
            occurredAt: '2026-06-01',
            attributes: {},
          ),
        );
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        GoRouter.of(tester.element(find.byType(AppShell)))
            .go('/apiaries/a1/activities/act1/edit');
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: 'the pinned bar must not overflow its Column',
        );
        expectFullyOnScreen(
          tester,
          find.byKey(const Key('activity-save-button')),
          reason: 'Save must stay on-screen in a short landscape body',
        );
        for (final key in const [
          Key('activity-save-button'),
          Key('activity-delete-button'),
        ]) {
          expectMinTapTarget(tester, find.byKey(key));
        }
      },
    );
  });

  group('a disease does not outlive the context that asked for it '
      '(#780, FR-AC-1, D-19)', () {
    void tallView(WidgetTester tester) {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Future<void> pick(WidgetTester tester, String field, String option) async {
      await tester.tap(find.byKey(Key(field)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    Future<void> pickContext(WidgetTester tester, String option) =>
        pick(tester, 'activity-treatment-context-field', option);

    Future<void> save(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('activity-save-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    Future<void> openTreatmentWithDisease(
      WidgetTester tester,
      _FakeActivitiesRepository repo,
    ) async {
      tallView(tester);
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      final router = GoRouter.of(tester.element(find.byType(AppShell)));
      router.go('/apiaries/a1/activities/new');
      await tester.pumpAndSettle();
      await pick(tester, 'activity-type-field', 'Treatment');
      await pickContext(tester, 'Specific disease/condition');
      await pick(tester, 'activity-disease-field', 'Varroosis');
    }

    void expectEmptyDiseaseField() {
      expect(find.byKey(const Key('activity-disease-field')), findsOneWidget);
      expect(find.text('Varroosis'), findsNothing);
    }

    testWidgets('switching to general saves no disease', (tester) async {
      final repo = _FakeActivitiesRepository();
      await openTreatmentWithDisease(tester, repo);

      await pickContext(tester, 'General / preventive');
      await pick(tester, 'activity-treatment-type-field', 'Thymol');
      await save(tester);

      expect(repo.created, hasLength(1));
      expect(repo.created.single.attributes.containsKey('disease'), isFalse);
    });

    testWidgets('switching back asks for the disease again', (tester) async {
      await openTreatmentWithDisease(tester, _FakeActivitiesRepository());

      await pickContext(tester, 'General / preventive');
      await pickContext(tester, 'Specific disease/condition');

      expectEmptyDiseaseField();
    });

    testWidgets('the two disease contexts share the value', (tester) async {
      await openTreatmentWithDisease(tester, _FakeActivitiesRepository());

      await pickContext(tester, 'Detection only (no treatment yet)');

      expect(find.text('Varroosis'), findsOneWidget);
    });

    testWidgets('a stored stale disease is dropped on load', (tester) async {
      tallView(tester);
      const stale = Activity(
        id: 'act1',
        apiaryId: 'a1',
        type: 'treatment',
        occurredAt: '2026-06-01',
        attributes: {
          'treatment_context': 'general_preventive',
          'treatment_type': 'Timol',
          'disease': 'Varroose',
        },
      );
      await tester.pumpWidget(
        _buildApp(repo: _FakeActivitiesRepository(existing: stale)),
      );
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(AppShell)))
          .go('/apiaries/a1/activities/act1/edit');
      await tester.pumpAndSettle();

      await pickContext(tester, 'Specific disease/condition');

      expectEmptyDiseaseField();
    });

    testWidgets('a journey default without a disease context leaves no '
        'hidden disease', (tester) async {
      tallView(tester);
      const journey = Journey(
        id: 'jt1',
        name: 'Spring Treatment',
        mainActivityType: 'treatment',
        status: journeyStatusOpen,
        defaultAttributes: {
          'treatment_context': 'general_preventive',
          'disease': 'Varroose',
        },
      );
      await _openAddActivityForm(
        tester,
        journeysRepo: _FakeJourneysRepository(matches: [journey]),
      );
      await pick(tester, 'activity-type-field', 'Treatment');

      await pickContext(tester, 'Specific disease/condition');

      expectEmptyDiseaseField();
    });
  });
}
