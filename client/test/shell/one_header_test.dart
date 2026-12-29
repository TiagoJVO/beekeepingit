import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/geo/device_location.dart';
import 'package:beekeepingit_client/features/activities/activities_repository.dart';
import 'package:beekeepingit_client/features/apiaries/apiaries_repository.dart';
import 'package:beekeepingit_client/features/history/history_repository.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/todos/todos_repository.dart';
import 'package:beekeepingit_client/theming/brand_widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../widget_test.dart' show FakeDeviceLocationService;

/// #1081 (FR-UX-2): the history and an apiary's activities have the shell's
/// header and back arrow only.
final _date = DateTime.utc(2026, 1, 1);

class _Profile extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'u1',
    name: 'Ana',
    email: 'ana@example.com',
    locale: 'en-GB',
    profileComplete: true,
    createdAt: _date,
    updatedAt: _date,
  );
}

class _Organization extends OrganizationController {
  @override
  Future<Organization?> build() async => Organization(
    id: 'org-1',
    name: 'Apiário',
    address: '',
    createdBy: 'u1',
    role: 'admin',
    createdAt: _date,
    updatedAt: _date,
  );
}

const _apiary = Apiary(id: 'a1', name: 'Serra Norte', hiveCount: 3);

void main() {
  for (final (route, title) in const [
    ('/apiaries/a1/history', 'History'),
    ('/apiaries/a1/activities/x1/history', 'History'),
    ('/journeys/j1/history', 'History'),
    ('/apiaries/a1/activities', 'Activities'),
  ]) {
    testWidgets('$route has one header, titled $title', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            isAuthenticatedProvider.overrideWithValue(true),
            deviceLocationServiceProvider.overrideWithValue(
              const FakeDeviceLocationService(),
            ),
            profileProvider.overrideWith(_Profile.new),
            organizationProvider.overrideWith(_Organization.new),
            apiariesStreamProvider.overrideWith(
              (ref) => Stream.value(const [_apiary]),
            ),
            apiaryByIdProvider.overrideWith((ref, id) => Stream.value(_apiary)),
            todosStreamProvider.overrideWith(
              (ref) => Stream.value(const <Todo>[]),
            ),
            activitiesByApiaryProvider.overrideWith(
              (ref, id) => Stream.value(const <Activity>[]),
            ),
            entityHistoryProvider.overrideWith(
              (ref, target) => Stream.value(const []),
            ),
          ],
          child: const BeekeepingitApp(),
        ),
      );
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(Navigator).first)).go(route);
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsOneWidget);
      expect(find.widgetWithText(AppBar, title), findsOneWidget);
      expect(find.byType(BackButtonIcon), findsNothing);
      expect(find.byKey(const Key('shell-back-button')), findsOneWidget);
      if (route.endsWith('activities')) {
        // The apiary names the list from inside the page.
        expect(
          find.widgetWithText(SectionHeader, _apiary.name),
          findsOneWidget,
        );
      }
    });
  }
}
