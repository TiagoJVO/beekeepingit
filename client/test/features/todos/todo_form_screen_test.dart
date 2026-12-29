import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todo_detail_screen.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/shell/app_shell.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';

/// A no-op [LocalStoreEngine] — [_FakeTodosRepository] overrides every method
/// the form touches, mirroring add_activity_screen_test.dart's/
/// journey_form_screen_test.dart's identical `_NoopLocalStore` fixture.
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

class _CreatedTodo {
  _CreatedTodo({
    required this.title,
    required this.priority,
    this.description,
    this.dueDate,
    this.assigneeId,
    this.apiaryId,
  });
  final String title;
  final String priority;
  final String? description;
  final String? dueDate;
  final String? assigneeId;
  final String? apiaryId;
}

class _UpdatedTodo {
  _UpdatedTodo({
    required this.id,
    required this.title,
    required this.priority,
    this.description,
    this.dueDate,
    this.assigneeId,
    this.apiaryId,
  });
  final String id;
  final String title;
  final String priority;
  final String? description;
  final String? dueDate;
  final String? assigneeId;
  final String? apiaryId;
}

/// Records create()/update()/complete()/reopen()/delete() calls so the
/// form's flows can be asserted without a real PowerSync backend — mirrors
/// add_activity_screen_test.dart's/journey_form_screen_test.dart's own fake
/// repositories, including their `throwOn*` flags.
class _FakeTodosRepository extends TodosRepository {
  _FakeTodosRepository({
    this.throwOnCreate = false,
    this.throwOnUpdate = false,
    this.throwOnDelete = false,
    this.throwOnGetById = false,
    this.throwOnComplete = false,
    this.throwOnReopen = false,
    this.existing,
  }) : super(_NoopLocalStore());

  final bool throwOnCreate;
  final bool throwOnUpdate;
  final bool throwOnDelete;
  bool throwOnGetById;
  final bool throwOnComplete;
  final bool throwOnReopen;
  final Todo? existing;

  final List<_CreatedTodo> created = [];
  final List<_UpdatedTodo> updated = [];
  final List<String> completed = [];
  final List<String> reopened = [];
  final List<String> deleted = [];

  @override
  Future<Todo?> getById(String id) async {
    if (throwOnGetById) throw Exception('boom-load');
    return existing;
  }

  @override
  Future<String> create({
    required String title,
    required String priority,
    String? description,
    String? dueDate,
    String? assigneeId,
    String? apiaryId,
  }) async {
    if (throwOnCreate) throw Exception('boom-create');
    created.add(
      _CreatedTodo(
        title: title,
        priority: priority,
        description: description,
        dueDate: dueDate,
        assigneeId: assigneeId,
        apiaryId: apiaryId,
      ),
    );
    return 'fake-${created.length - 1}';
  }

  @override
  Future<void> update(
    String id, {
    required String title,
    required String priority,
    String? description,
    String? dueDate,
    String? assigneeId,
    String? apiaryId,
  }) async {
    if (throwOnUpdate) throw Exception('boom-update');
    updated.add(
      _UpdatedTodo(
        id: id,
        title: title,
        priority: priority,
        description: description,
        dueDate: dueDate,
        assigneeId: assigneeId,
        apiaryId: apiaryId,
      ),
    );
  }

  @override
  Future<void> complete(String id) async {
    if (throwOnComplete) throw Exception('boom-complete');
    completed.add(id);
  }

  @override
  Future<void> reopen(String id) async {
    if (throwOnReopen) throw Exception('boom-reopen');
    reopened.add(id);
  }

  @override
  Future<void> delete(String id) async {
    if (throwOnDelete) throw Exception('boom-delete');
    deleted.add(id);
  }
}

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

const _apiaryA = Apiary(id: 'a1', name: 'Monte Alto', hiveCount: 4);
const _apiaryB = Apiary(id: 'a2', name: 'Serra Norte', hiveCount: 2);
const _memberNames = {'m1': 'Maria Silva', 'm2': 'Joao Costa'};

Widget _buildApp({
  required _FakeTodosRepository repo,
  List<Apiary> apiaries = const [_apiaryA, _apiaryB],
  Map<String, String> memberNames = _memberNames,
}) {
  return ProviderScope(
    overrides: [
      isAuthenticatedProvider.overrideWithValue(true),
      apiariesStreamProvider.overrideWith((ref) => Stream.value(apiaries)),
      todosStreamProvider.overrideWith((ref) => Stream.value(const <Todo>[])),
      memberNamesProvider.overrideWith((ref) async => memberNames),
      profileProvider.overrideWith(_CompleteProfileController.new),
      organizationProvider.overrideWith(_ExistingOrganizationController.new),
      todosRepositoryProvider.overrideWith((ref) async => repo),
    ],
    child: const BeekeepingitApp(),
  );
}

/// The todo form's fields (title/description/due date/priority/assignee
/// picker/apiary picker) exceed the default 800x600 test viewport — mirrors
/// journey_form_screen_test.dart's/add_activity_screen_test.dart's own fix.
///
/// The ACTIONS need no such help since #357 pinned them outside the scroll
/// view; `_pinnedActionTests` below deliberately uses a short viewport
/// instead, which is where that matters.
void _useTallViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _goToNewForm(
  WidgetTester tester, {
  required _FakeTodosRepository repo,
  String? initialApiaryId,
}) async {
  _useTallViewport(tester);
  await tester.pumpWidget(_buildApp(repo: repo));
  await tester.pumpAndSettle();
  final router = GoRouter.of(tester.element(find.byType(AppShell)));
  router.go(
    initialApiaryId == null
        ? '/todos/new'
        : '/todos/new?apiaryId=$initialApiaryId',
  );
  await tester.pumpAndSettle();
}

Future<void> _goToEditForm(
  WidgetTester tester, {
  required _FakeTodosRepository repo,
  String todoId = 't1',
}) async {
  _useTallViewport(tester);
  await tester.pumpWidget(_buildApp(repo: repo));
  await tester.pumpAndSettle();
  final router = GoRouter.of(tester.element(find.byType(AppShell)));
  router.go('/todos/$todoId/edit');
  await tester.pumpAndSettle();
}

/// Pumps a bounded number of frames rather than [WidgetTester.pumpAndSettle]
/// — mirrors activity_detail_screen_test.dart's own documented workaround:
/// after a successful save this form navigates to `/todos/:id`, whose
/// `todoByIdProvider` watch never resolves in this PowerSync-less
/// environment (the fake repository's underlying `_NoopLocalStore.watch()`
/// never emits), leaving an indefinite `CircularProgressIndicator` that
/// `pumpAndSettle()` would time out waiting on.
Future<void> _pumpBounded(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Drives the REAL `showDatePicker` calendar dialog (#370): opens the picker
/// from [fieldKey], taps [day] in the month grid, and confirms with the
/// dialog's own `MaterialLocalizations`-provided confirm label (no hardcoded
/// English string).
///
/// Deliberately generic in [fieldKey] so the identical pattern can be reused
/// for `add_activity_screen.dart`'s `occurredAt` field, which is the same
/// shape and is likewise not UI-driven in its own tests yet (#370's note).
///
/// Determinism: `showDatePicker`'s `initialDate` decides WHICH month the grid
/// opens on, and both screens default it to `DateTime.now()` when the field
/// is empty. So callers must drive this from an already-set date (an edit
/// form pre-filled via `getById`) rather than an empty field — otherwise the
/// day tapped here lands in whatever month "today" happens to be and the test
/// drifts/goes flaky near month boundaries.
Future<void> _pickDayInDatePicker(
  WidgetTester tester, {
  required Key fieldKey,
  required int day,
}) async {
  await tester.tap(find.byKey(fieldKey));
  await tester.pumpAndSettle();

  expect(find.byType(DatePickerDialog), findsOneWidget);
  final materialL10n = MaterialLocalizations.of(
    tester.element(find.byType(DatePickerDialog)),
  );

  await tester.tap(
    find.descendant(
      of: find.byType(DatePickerDialog),
      matching: find.text('$day'),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.widgetWithText(TextButton, materialL10n.okButtonLabel));
  await tester.pumpAndSettle();
}

void main() {
  group('create (#293, FR-TD-1)', () {
    testWidgets('saving without a title is blocked', (tester) async {
      final repo = _FakeTodosRepository();
      await _goToNewForm(tester, repo: repo);

      await tester.tap(find.byKey(const Key('todo-save-button')));
      await tester.pumpAndSettle();

      expect(repo.created, isEmpty);
      expect(find.text('Title is required.'), findsOneWidget);
    });

    testWidgets(
      'a valid create calls create() with all fields, defaulting priority '
      'to medium, and omitted due-date/assignee/apiary as null',
      (tester) async {
        final repo = _FakeTodosRepository();
        await _goToNewForm(tester, repo: repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Inspect hive 3',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.created, hasLength(1));
        final saved = repo.created.single;
        expect(saved.title, 'Inspect hive 3');
        expect(saved.priority, 'medium');
        expect(saved.description, isNull);
        expect(saved.dueDate, isNull);
        expect(saved.assigneeId, isNull);
        expect(saved.apiaryId, isNull);
      },
    );

    testWidgets('a valid create with every field set passes them all through', (
      tester,
    ) async {
      final repo = _FakeTodosRepository();
      await _goToNewForm(tester, repo: repo);

      await tester.enterText(
        find.byKey(const Key('todo-title-field')),
        'Order syrup',
      );
      await tester.enterText(
        find.byKey(const Key('todo-description-field')),
        'Enough for 6 hives',
      );
      await tester.tap(find.byKey(const Key('todo-priority-field')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('todo-assignee-option-m1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('todo-apiary-option-a1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('todo-save-button')));
      await _pumpBounded(tester);

      expect(repo.created, hasLength(1));
      final saved = repo.created.single;
      expect(saved.title, 'Order syrup');
      expect(saved.description, 'Enough for 6 hives');
      expect(saved.priority, 'high');
      expect(saved.assigneeId, 'm1');
      expect(saved.apiaryId, 'a1');
    });

    testWidgets(
      'create mode pre-selects the apiary passed via initialApiaryId (#389)',
      (tester) async {
        final repo = _FakeTodosRepository();
        await _goToNewForm(tester, repo: repo, initialApiaryId: 'a1');

        // The apiary picker (#293) shows Monte Alto (a1) already selected —
        // preserves the create-from-apiary-detail flow that used to go
        // through #52's own quick-create sheet's read-only chip.
        expect(
          find.descendant(
            of: find.byKey(const Key('todo-apiary-option-a1')),
            matching: find.byIcon(Icons.radio_button_checked),
          ),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Check queen',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.created, hasLength(1));
        expect(repo.created.single.apiaryId, 'a1');
      },
    );

    testWidgets(
      'create mode with initialApiaryId still allows changing the apiary '
      'via TodoApiaryPickerField (#389)',
      (tester) async {
        final repo = _FakeTodosRepository();
        await _goToNewForm(tester, repo: repo, initialApiaryId: 'a1');

        await tester.tap(find.byKey(const Key('todo-apiary-option-a2')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Check queen',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.created, hasLength(1));
        expect(repo.created.single.apiaryId, 'a2');
      },
    );

    testWidgets(
      'a failing create() keeps the form open and shows an error, not an '
      'indefinite spinner',
      (tester) async {
        final repo = _FakeTodosRepository(throwOnCreate: true);
        await _goToNewForm(tester, repo: repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Inspect hive 3',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.text('Could not save the todo. Try again.'),
          findsOneWidget,
        );
        expect(find.textContaining('boom'), findsNothing);
      },
    );

    testWidgets(
      'a successful create navigates to the new todo\'s detail, leaving the '
      'form',
      (tester) async {
        final repo = _FakeTodosRepository();
        await _goToNewForm(tester, repo: repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Inspect hive 3',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.created, hasLength(1));
        expect(find.byKey(const Key('todo-title-field')), findsNothing);
        // Since #633 pinned the detail screen's edit action inside its own
        // data-loaded body (previously it lived on the Scaffold's
        // floatingActionButton, which rendered even during a loading
        // state), it no longer renders while the detail screen's own data
        // watch is still loading (see _pumpBounded's doc comment) — so
        // asserting the route itself is what actually proves we left the
        // form for the detail screen, rather than a widget that happens not
        // to be mounted yet.
        expect(find.byType(TodoDetailScreen), findsOneWidget);
      },
    );
  });

  group('edit (#293, FR-TD-1)', () {
    Todo existingTodo({
      String status = 'open',
      String? dueDate,
      String? completedAt,
      String? assigneeId,
      String? apiaryId,
    }) => Todo(
      id: 't1',
      title: 'Existing todo',
      description: 'Some notes',
      priority: 'low',
      status: status,
      dueDate: dueDate,
      completedAt: completedAt,
      assigneeId: assigneeId,
      apiaryId: apiaryId,
    );

    testWidgets('pre-fills every field from getById', (tester) async {
      final repo = _FakeTodosRepository(
        existing: existingTodo(
          dueDate: '2026-08-01',
          assigneeId: 'm1',
          apiaryId: 'a1',
        ),
      );
      await _goToEditForm(tester, repo: repo);

      final titleField = tester.widget<TextFormField>(
        find.byKey(const Key('todo-title-field')),
      );
      expect(titleField.controller!.text, 'Existing todo');
      final descField = tester.widget<TextFormField>(
        find.byKey(const Key('todo-description-field')),
      );
      expect(descField.controller!.text, 'Some notes');
      expect(find.text('Low'), findsOneWidget);
      expect(find.text('Maria Silva'), findsOneWidget);
      expect(find.text('Monte Alto'), findsOneWidget);
      // A complete-toggle and a delete affordance are both present in edit
      // mode.
      expect(
        find.byKey(const Key('todo-complete-toggle-button')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('todo-delete-button')), findsOneWidget);
    });

    testWidgets(
      'a valid edit calls update() (never create()) with all six fields as '
      'a full resubmit',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(
            dueDate: '2026-08-01',
            assigneeId: 'm1',
            apiaryId: 'a1',
          ),
        );
        await _goToEditForm(tester, repo: repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Renamed todo',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.created, isEmpty);
        expect(repo.updated, hasLength(1));
        final saved = repo.updated.single;
        expect(saved.id, 't1');
        expect(saved.title, 'Renamed todo');
        expect(saved.description, 'Some notes');
        expect(saved.priority, 'low');
        expect(saved.dueDate, '2026-08-01');
        expect(saved.assigneeId, 'm1');
        expect(saved.apiaryId, 'a1');
      },
    );

    testWidgets(
      'clearing the due date resubmits it as null, leaving everything else '
      'unchanged',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(
            dueDate: '2026-08-01',
            assigneeId: 'm1',
            apiaryId: 'a1',
          ),
        );
        await _goToEditForm(tester, repo: repo);

        expect(
          find.byKey(const Key('todo-due-date-clear-button')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('todo-due-date-clear-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.updated.single.dueDate, isNull);
        expect(repo.updated.single.assigneeId, 'm1');
        expect(repo.updated.single.apiaryId, 'a1');
      },
    );

    testWidgets(
      'picking a new due date through the real showDatePicker UI displays it '
      'and resubmits it (#370)',
      (tester) async {
        final repo = _FakeTodosRepository(
          // Pins the picker's `initialDate` (and therefore the month the grid
          // opens on) to August 2026 — see _pickDayInDatePicker's note on
          // determinism.
          existing: existingTodo(
            dueDate: '2026-08-01',
            assigneeId: 'm1',
            apiaryId: 'a1',
          ),
        );
        await _goToEditForm(tester, repo: repo);
        expect(find.text('1 Aug 2026'), findsOneWidget);

        await _pickDayInDatePicker(
          tester,
          fieldKey: const Key('todo-due-date-field'),
          day: 15,
        );

        // Displayed on the field...
        expect(find.text('15 Aug 2026'), findsOneWidget);
        expect(find.text('1 Aug 2026'), findsNothing);

        // ...and persisted through save.
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.updated, hasLength(1));
        expect(repo.updated.single.dueDate, '2026-08-15');
        expect(repo.updated.single.assigneeId, 'm1');
        expect(repo.updated.single.apiaryId, 'a1');
      },
    );

    testWidgets(
      'changing the assignee resubmits the new assignee, apiary unchanged',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(assigneeId: 'm1', apiaryId: 'a1'),
        );
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-assignee-option-m2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.updated.single.assigneeId, 'm2');
        expect(repo.updated.single.apiaryId, 'a1');
      },
    );

    testWidgets(
      'clearing the apiary association resubmits it as null, assignee '
      'unchanged',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(assigneeId: 'm1', apiaryId: 'a1'),
        );
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-apiary-option-none')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.updated.single.apiaryId, isNull);
        expect(repo.updated.single.assigneeId, 'm1');
      },
    );

    testWidgets(
      'a failing update() keeps the form open and shows an error, not an '
      'indefinite spinner',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(),
          throwOnUpdate: true,
        );
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-save-button')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.text('Could not save the todo. Try again.'),
          findsOneWidget,
        );
        expect(find.textContaining('boom'), findsNothing);
      },
    );

    testWidgets('no form when the record cannot be read, and Try again '
        'loads it (#1077)', (tester) async {
      final repo = _FakeTodosRepository(throwOnGetById: true);
      await _goToEditForm(tester, repo: repo);

      expect(find.byKey(const Key('todo-title-field')), findsNothing);
      expect(find.byKey(const Key('todo-save-button')), findsNothing);

      repo.throwOnGetById = false;
      await tester.tap(find.byKey(const Key('load-error-retry')));
      await tester.pumpAndSettle();

      expect(find.text('Could not load the todo.'), findsNothing);
    });

    testWidgets('no form for a record that is not on this device (#1077)', (
      tester,
    ) async {
      final repo = _FakeTodosRepository();
      await _goToEditForm(tester, repo: repo);

      expect(
        find.text(
          'This record is not on this device. It may not have synced yet.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('todo-title-field')), findsNothing);
      expect(find.byKey(const Key('todo-save-button')), findsNothing);
    });

    testWidgets(
      'a failing load resets busy and shows an error, not an indefinite '
      'spinner',
      (tester) async {
        final repo = _FakeTodosRepository(throwOnGetById: true);
        await _goToEditForm(tester, repo: repo);

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Could not load the todo.'), findsOneWidget);
        expect(find.textContaining('boom'), findsNothing);
      },
    );

    // A field loaded over its maxLength (another client, or an older limit)
    // must still be able to show an error (#803).
    testWidgets('a title loaded over its maxLength shows its error without '
        'crashing', (tester) async {
      final repo = _FakeTodosRepository(
        existing: Todo(
          id: 't1',
          title: ' ' * 501,
          priority: 'low',
          status: 'open',
        ),
      );
      await _goToEditForm(tester, repo: repo);

      await tester.tap(find.byKey(const Key('todo-save-button')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Title is required.'), findsOneWidget);
      expect(find.text('501/500'), findsOneWidget);
      expect(repo.updated, isEmpty);
    });

    testWidgets('a title loaded over its maxLength is not shortened', (
      tester,
    ) async {
      final title = 'a' * 501;
      final repo = _FakeTodosRepository(
        existing: Todo(id: 't1', title: title, priority: 'low', status: 'open'),
      );
      await _goToEditForm(tester, repo: repo);

      final field = tester.widget<TextFormField>(
        find.byKey(const Key('todo-title-field')),
      );
      expect(field.controller!.text, title);
    });

    group('complete/reopen toggle (#293, FR-TD-1)', () {
      testWidgets(
        'tapping the toggle on an open todo calls complete(), updates in '
        'place, and does not navigate away',
        (tester) async {
          final repo = _FakeTodosRepository(existing: existingTodo());
          await _goToEditForm(tester, repo: repo);

          await tester.tap(
            find.byKey(const Key('todo-complete-toggle-button')),
          );
          await tester.pumpAndSettle();

          expect(repo.completed, ['t1']);
          expect(repo.reopened, isEmpty);
          // Still on the form (no navigation) — the label flipped to Reopen.
          expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
          expect(find.text('Reopen'), findsOneWidget);
          expect(find.textContaining('Todo marked complete.'), findsOneWidget);
        },
      );

      testWidgets(
        'tapping the toggle on a done todo calls reopen(), updates in place',
        (tester) async {
          final repo = _FakeTodosRepository(
            existing: existingTodo(
              status: 'done',
              completedAt: '2026-07-01T00:00:00Z',
            ),
          );
          await _goToEditForm(tester, repo: repo);

          await tester.tap(
            find.byKey(const Key('todo-complete-toggle-button')),
          );
          await tester.pumpAndSettle();

          expect(repo.reopened, ['t1']);
          expect(repo.completed, isEmpty);
          expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
          expect(find.textContaining('Mark as complete'), findsOneWidget);
        },
      );

      testWidgets('a failing toggle shows an error and stays on the form', (
        tester,
      ) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(),
          throwOnComplete: true,
        );
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-complete-toggle-button')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not update the todo. Try again.'),
          findsOneWidget,
        );
        expect(find.textContaining('boom'), findsNothing);
        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
      });

      testWidgets(
        'a failing reopen toggle shows an error and stays on the form',
        (tester) async {
          final repo = _FakeTodosRepository(
            existing: existingTodo(
              status: 'done',
              completedAt: '2026-07-01T00:00:00Z',
            ),
            throwOnReopen: true,
          );
          await _goToEditForm(tester, repo: repo);

          await tester.tap(
            find.byKey(const Key('todo-complete-toggle-button')),
          );
          await tester.pumpAndSettle();

          expect(
            find.text('Could not update the todo. Try again.'),
            findsOneWidget,
          );
          expect(find.textContaining('boom'), findsNothing);
          expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
        },
      );
    });

    group('delete (#293, FR-TD-1)', () {
      testWidgets('tapping delete opens a confirm dialog; cancel is a no-op', (
        tester,
      ) async {
        final repo = _FakeTodosRepository(existing: existingTodo());
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-delete-button')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('todo-delete-confirm-dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('todo-delete-confirm-cancel')));
        await tester.pumpAndSettle();

        expect(repo.deleted, isEmpty);
        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
      });

      testWidgets('confirming delete calls delete() and navigates to /todos', (
        tester,
      ) async {
        final repo = _FakeTodosRepository(existing: existingTodo());
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-delete-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('todo-delete-confirm-delete')));
        await tester.pumpAndSettle();

        expect(repo.deleted, ['t1']);
        expect(find.byKey(const Key('todo-title-field')), findsNothing);
      });

      testWidgets('a failing delete() keeps the form open and shows an error', (
        tester,
      ) async {
        final repo = _FakeTodosRepository(
          existing: existingTodo(),
          throwOnDelete: true,
        );
        await _goToEditForm(tester, repo: repo);

        await tester.tap(find.byKey(const Key('todo-delete-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('todo-delete-confirm-delete')));
        await tester.pumpAndSettle();

        expect(
          find.text('Could not delete the todo. Try again.'),
          findsOneWidget,
        );
        expect(find.textContaining('boom'), findsNothing);
        expect(find.byKey(const Key('todo-title-field')), findsOneWidget);
      });
    });
  });

  group(
    'accessibility (D-18, docs/design/accessibility-field-ux-checklist.md)',
    () {
      testWidgets(
        'the save button meets the 56px field-action height, and every '
        'other interactive control meets the 44x44 minimum',
        (tester) async {
          final repo = _FakeTodosRepository(
            existing: const Todo(
              id: 't1',
              title: 'Existing todo',
              priority: 'low',
              status: 'open',
              dueDate: '2026-08-01',
              assigneeId: 'm1',
              apiaryId: 'a1',
            ),
          );
          await _goToEditForm(tester, repo: repo);

          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-save-button')),
            minSize: kFieldActionButtonHeight,
          );
          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-complete-toggle-button')),
          );
          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-delete-button')),
          );
          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-due-date-clear-button')),
          );
          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-assignee-option-m1')),
          );
          expectMinTapTarget(
            tester,
            find.byKey(const Key('todo-apiary-option-a1')),
          );
          expectHasSemanticsLabel(tester, const Key('todo-assignee-option-m1'));
          expectHasSemanticsLabel(tester, const Key('todo-apiary-option-a1'));
        },
      );
    },
  );

  /// Save-time validation parity (#597, FR-OF-2, D-12, sync.md §9): the same
  /// evaluator and the same shared description the pre-push check runs, moved
  /// to the moment the beekeeper presses Save.
  group('save-time validation parity (#597)', () {
    /// One over `todo.title`'s limit, set on the controller because typing
    /// stops at the limit.
    final overlongTitle = '🐝' * 501;

    testWidgets('a title of exactly the limit, accented, saves (#1002)', (
      tester,
    ) async {
      final repo = _FakeTodosRepository();
      await _goToNewForm(tester, repo: repo);
      await tester.enterText(
        find.byKey(const Key('todo-title-field')),
        'ç' * 500,
      );
      await tester.tap(find.byKey(const Key('todo-save-button')));
      await _pumpBounded(tester);

      expect(repo.created.single.title, 'ç' * 500);
    });

    testWidgets('deleting from an over-long title keeps its end (#1002)', (
      tester,
    ) async {
      await _goToNewForm(tester, repo: _FakeTodosRepository());
      final title = find.descendant(
        of: find.byKey(const Key('todo-title-field')),
        matching: find.byType(EditableText),
      );
      final controller = tester.widget<EditableText>(title).controller;
      controller.text = '${'a' * 510}end';

      await tester.enterText(title, '${'a' * 509}end');

      expect(controller.text, '${'a' * 509}end');
    });

    testWidgets('typing stops at the limit counted in characters (#1002)', (
      tester,
    ) async {
      await _goToNewForm(tester, repo: _FakeTodosRepository());
      await tester.enterText(
        find.byKey(const Key('todo-title-field')),
        '👨‍👩‍👧' * 101,
      );
      await tester.pump();

      expect(find.text('👨‍👩‍👧' * 100), findsOneWidget);
    });

    testWidgets(
      'a title the server would reject is caught in the form — the todo is '
      'never created, and the offending field says why',
      (tester) async {
        final repo = _FakeTodosRepository();
        await _goToNewForm(tester, repo: repo);
        tester
                .widget<EditableText>(
                  find.descendant(
                    of: find.byKey(const Key('todo-title-field')),
                    matching: find.byType(EditableText),
                  ),
                )
                .controller
                .text =
            overlongTitle;
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await tester.pumpAndSettle();

        expect(repo.created, isEmpty);
        expect(find.text('Title: this text is too long.'), findsOneWidget);
        // Real text in the semantics tree, not colour alone (WCAG 2.2 AA).
        expect(
          tester.getSemantics(find.text('Title: this text is too long.')).label,
          contains('too long'),
        );
      },
    );

    testWidgets('a valid todo still saves — the check adds no false positive', (
      tester,
    ) async {
      final repo = _FakeTodosRepository();
      await _goToNewForm(tester, repo: repo);
      await tester.enterText(
        find.byKey(const Key('todo-title-field')),
        'Rever alças da Encosta',
      );
      await tester.enterText(
        find.byKey(const Key('todo-description-field')),
        'Antes da próxima colheita.',
      );
      await tester.tap(find.byKey(const Key('todo-save-button')));
      await _pumpBounded(tester);

      expect(repo.created, hasLength(1));
      expect(repo.created.single.title, 'Rever alças da Encosta');
    });

    testWidgets(
      'an EDIT is validated as the patch it queues, not as a full row',
      (tester) async {
        // #378 seen from the form: an edit queues a `patch`, where the server
        // applies none of its `put`-only `required` rules. Validating it as a
        // `put` would block edits the server accepts — the one direction this
        // check must never take.
        final repo = _FakeTodosRepository(
          existing: const Todo(
            id: 't1',
            title: 'Existing todo',
            priority: 'low',
            status: 'open',
          ),
        );
        await _goToEditForm(tester, repo: repo);
        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Rever alças da Encosta',
        );
        await tester.tap(find.byKey(const Key('todo-save-button')));
        await _pumpBounded(tester);

        expect(repo.updated, hasLength(1));
        expect(repo.updated.single.title, 'Rever alças da Encosta');
      },
    );

    testWidgets('correcting the field lets the same save through', (
      tester,
    ) async {
      final repo = _FakeTodosRepository();
      await _goToNewForm(tester, repo: repo);
      tester
              .widget<EditableText>(
                find.descendant(
                  of: find.byKey(const Key('todo-title-field')),
                  matching: find.byType(EditableText),
                ),
              )
              .controller
              .text =
          overlongTitle;
      await tester.tap(find.byKey(const Key('todo-save-button')));
      await tester.pumpAndSettle();
      expect(repo.created, isEmpty);

      await tester.enterText(
        find.byKey(const Key('todo-title-field')),
        'Rever alças',
      );
      await tester.tap(find.byKey(const Key('todo-save-button')));
      await _pumpBounded(tester);

      expect(repo.created, hasLength(1));
      expect(find.text('Title: this text is too long.'), findsNothing);
    });
  });

  _pinnedActionTests();
}

/// Sets an explicit [viewport] rather than [_useTallViewport]'s — the
/// pinning tests below need the form laid out at a height a real phone in
/// the field actually has.
void _useViewport(WidgetTester tester, Size viewport) {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// #357 — the actions live in a bar pinned OUTSIDE the scroll view, so they
/// are on screen at every scroll offset. The hazard here is the milder
/// sibling of #341's: this form embeds no gesture-swallowing map, but its
/// assignee and apiary pickers are bounded, inner-scrollable lists that trap
/// a drag started over them, so an action parked at the end of the outer
/// scrollable is a fight to reach on a short viewport (FR-UX-1, FR-AX-1,
/// D-18).
void _pinnedActionTests() {
  group('the primary action stays pinned at a short viewport '
      '(FR-UX-1, FR-AX-1, D-18, #357)', () {
    // A 400x640 phone held at arm's length in a bee suit — shorter than this
    // form's content, which is exactly the case the pinning exists for.
    const shortViewport = Size(400, 640);

    Future<void> goToNewFormShort(
      WidgetTester tester,
      _FakeTodosRepository repo,
    ) async {
      _useViewport(tester, shortViewport);
      await tester.pumpWidget(_buildApp(repo: repo));
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(AppShell))).go('/todos/new');
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Save is on-screen and actually creates the todo without scrolling',
      (tester) async {
        final repo = _FakeTodosRepository();
        await goToNewFormShort(tester, repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Rever alças',
        );
        await tester.pump();

        // Deliberately NO ensureVisible before any of this — that is the
        // whole point of a pinned action bar.
        final save = find.byKey(const Key('todo-save-button'));
        expectFullyOnScreen(
          tester,
          save,
          reason: 'Save must be fully on-screen on a short viewport',
        );
        expectMinTapTarget(tester, save);
        expectHasSemanticsLabel(tester, const Key('todo-save-button'));

        await tester.tap(save);
        await _pumpBounded(tester);

        expect(
          repo.created,
          hasLength(1),
          reason:
              'tapping the pinned Save must create the todo, not silently '
              'no-op',
        );
        expect(repo.created.single.title, 'Rever alças');
      },
    );

    testWidgets(
      'Save stays on-screen mid-scroll, with the drag that would reach it '
      'swallowed by the assignee picker',
      (tester) async {
        final repo = _FakeTodosRepository();
        await goToNewFormShort(tester, repo);

        await tester.enterText(
          find.byKey(const Key('todo-title-field')),
          'Rever alças',
        );
        await tester.pump();

        // Park the form mid-scroll, then keep dragging — but over the
        // assignee picker's own bounded list, which consumes the gesture
        // instead of passing it to the form. That is the trap: the user
        // swipes up and the form does not move, so a trailing action never
        // arrives.
        await tester.drag(
          find.byKey(const Key('todo-title-field')),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        await tester.drag(
          find.byKey(const Key('todo-assignee-list')),
          const Offset(0, -400),
        );
        await tester.pumpAndSettle();

        final save = find.byKey(const Key('todo-save-button'));
        expectFullyOnScreen(
          tester,
          save,
          reason:
              'Save must stay on-screen when the drag that would reach it is '
              'swallowed by the inner picker',
        );
        expectMinTapTarget(tester, save);

        await tester.tap(save);
        await _pumpBounded(tester);

        expect(repo.created, hasLength(1));
      },
    );

    testWidgets(
      'the edit form pins the complete toggle and Delete alongside Save',
      (tester) async {
        final repo = _FakeTodosRepository(
          existing: const Todo(
            id: 't1',
            title: 'Existing todo',
            description: 'Some notes',
            priority: 'low',
            status: 'open',
          ),
        );
        _useViewport(tester, shortViewport);
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        GoRouter.of(tester.element(find.byType(AppShell))).go('/todos/t1/edit');
        await tester.pumpAndSettle();

        for (final key in const [
          Key('todo-save-button'),
          Key('todo-complete-toggle-button'),
          Key('todo-delete-button'),
        ]) {
          final finder = find.byKey(key);
          expectFullyOnScreen(
            tester,
            finder,
            reason: '$key must be pinned on-screen on a short viewport',
          );
          expectMinTapTarget(tester, finder);
        }
      },
    );

    testWidgets(
      'the three-action edit bar fits a short landscape body instead of '
      'overflowing and clipping Delete',
      (tester) async {
        // A handset in landscape leaves the shell body shorter than the
        // edit-mode bar's own height. A fixed-height bar in a Column would
        // hand the scroll view 0px, overflow the Column, and paint the
        // destructive Delete clipped under the navigation bar — below the
        // 44x44 floor (D-18) this very pinning is meant to protect.
        _useViewport(tester, const Size(740, 360));
        final repo = _FakeTodosRepository(
          existing: const Todo(
            id: 't1',
            title: 'Existing todo',
            description: 'Some notes',
            priority: 'low',
            status: 'open',
          ),
        );
        await tester.pumpWidget(_buildApp(repo: repo));
        await tester.pumpAndSettle();
        GoRouter.of(tester.element(find.byType(AppShell))).go('/todos/t1/edit');
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: 'the pinned bar must not overflow its Column',
        );

        // Save is what the user came for — it stays reachable without
        // scrolling even here.
        expectFullyOnScreen(
          tester,
          find.byKey(const Key('todo-save-button')),
          reason: 'Save must stay on-screen in a short landscape body',
        );
        for (final key in const [
          Key('todo-save-button'),
          Key('todo-complete-toggle-button'),
          Key('todo-delete-button'),
        ]) {
          expectMinTapTarget(tester, find.byKey(key));
        }
      },
    );
  });
}
