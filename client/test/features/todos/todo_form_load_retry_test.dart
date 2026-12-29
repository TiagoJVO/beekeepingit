// An edit form only `ref.read`s its repository, so nothing would run a retry
// scheduled there: once the sync engine has given up, the load must end in the
// error view (#1077).

import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/todos/todo_form_screen.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _NoOrganization extends OrganizationController {
  @override
  Future<Organization?> build() async => null;
}

void main() {
  testWidgets('a failing sync engine shows the error view, and Try again '
      'opens it again', (tester) async {
    var opens = 0;
    await tester.pumpWidget(
      ProviderScope(
        // Stands for an engine that has used up its own retries. The
        // repository providers declare their own, which this does not touch.
        retry: (_, _) => null,
        overrides: [
          powerSyncProvider.overrideWith((ref) async {
            opens++;
            throw Exception('database is locked');
          }),
          organizationProvider.overrideWith(_NoOrganization.new),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: TodoFormScreen(todoId: 't1')),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(find.byKey(const Key('load-error-retry')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    final before = opens;
    await tester.tap(find.byKey(const Key('load-error-retry')));
    await tester.pump();
    expect(opens, greaterThan(before));
  });
}
