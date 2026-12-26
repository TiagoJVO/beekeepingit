import 'package:beekeepingit_client/app.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// #909 (FR-UX-1) — screens keep their Material page transition.
///
/// None of the routes in `app_router.dart` set a `pageBuilder`, so go_router
/// picks the page type itself: a [MaterialPage] when it finds a [MaterialApp]
/// above it, otherwise a [NoTransitionPage] that swaps screens instantly. It
/// looks for the `MaterialApp` of one specific library, so when the app and
/// go_router use different ones (Flutter's own and `material_ui`'s), every
/// transition disappears while everything else keeps working.
///
/// This therefore pumps the real [BeekeepingitApp]; a test-only `MaterialApp`
/// would not prove which one the app uses.
void main() {
  testWidgets('a routed screen is a MaterialPage with a transition (#909)', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [isAuthenticatedProvider.overrideWithValue(false)],
        child: const BeekeepingitApp(),
      ),
    );
    await tester.pumpAndSettle();

    final screen = find.byType(Scaffold).first;
    final route = ModalRoute.of(tester.element(screen))!;

    expect(route.settings, isA<MaterialPage<void>>());
    expect(route.transitionDuration, greaterThan(Duration.zero));
  });
}
