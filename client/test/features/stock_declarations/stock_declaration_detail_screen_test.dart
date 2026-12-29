import 'dart:async';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/l10n/supported_locales.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_schema.dart';
import 'package:beekeepingit_client/features/history/history_repository.dart';
import 'package:beekeepingit_client/features/members/members_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:beekeepingit_client/features/stock_declarations/stock_declaration_detail_screen.dart';
import 'package:beekeepingit_client/features/stock_declarations/stock_declarations_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

/// A declaration's detail: what was filed, and its history (#643, FR-AP-10).
class _NoProfile extends ProfileController {
  @override
  Future<Profile> build() async => Profile(
    id: 'u1',
    name: 'Ana',
    email: 'ana@example.com',
    locale: 'en',
    profileComplete: true,
    createdAt: DateTime.utc(2026, 1, 1),
    updatedAt: DateTime.utc(2026, 1, 1),
  );
}

/// The synced history rows on the device.
class _HistoryStore implements LocalStoreEngine {
  @override
  Stream<List<Map<String, Object?>>> watch(
    String sql, [
    List<Object?> args = const [],
  ]) {
    const leg = [stockDeclarationEntityType, 'd1'];
    expect(args, [...leg, ...leg]);
    return Stream.value([
      for (var i = 0; i < 7; i++)
        {
          'id': 'h$i',
          'entity_type': stockDeclarationEntityType,
          'entity_id': 'd1',
          'event_kind': 'update',
          'actor_user_id': 'u1',
          'recorded_at': '2026-09-1${i}T10:00:00Z',
          'changed_fields': '["declared_on","total_hive_count","breakdown"]',
          'change': '{}',
        },
    ]);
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
  ]) async => const [];
  @override
  Future<void> execute(String sql, [List<Object?> args = const []]) async {}
  @override
  Future<void> clear() async {}
}

Widget _buildScreen(String id) => ProviderScope(
  overrides: [
    profileProvider.overrideWith(_NoProfile.new),
    memberNamesProvider.overrideWith((ref) async => const <String, String>{}),
    stockDeclarationsStreamProvider.overrideWith(
      (ref) => Stream.value([
        StockDeclaration(
          id: 'd1',
          registrationNumber: 'PT-111',
          declaredOn: DateTime(2026, 9, 12),
          totalHiveCount: 30,
          notes: 'Filed on the portal',
          breakdown: const [
            StockDeclarationApiary(
              apiaryId: 'a1',
              name: 'Old name',
              hiveCount: 30,
            ),
          ],
        ),
      ]),
    ),
    // Offline: any request fails the test.
    historyRepositoryProvider.overrideWith(
      (ref) async => HistoryRepository(
        _HistoryStore(),
        ApiClient(
          ref,
          httpClient: MockClient((request) async {
            fail('unexpected request ${request.url}');
            // ignore: dead_code
            return http.Response('', 500);
          }),
        ),
      ),
    ),
  ],
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: kSupportedLocales,
    home: StockDeclarationDetailScreen(declarationId: id),
  ),
);

void main() {
  testWidgets('shows the date, number, total, note and saved breakdown, and '
      'the whole history, offline', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_buildScreen('d1'));
    await tester.pumpAndSettle();

    for (final text in [
      '12 Sept 2026',
      'PT-111',
      'Note',
      'Filed on the portal',
      'Old name',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(find.text('30 hives'), findsNWidgets(2));
    // Every entry, no cap and no "view all".
    expect(find.text('Updated'), findsNWidgets(7));
    expect(find.byKey(const Key('history-view-all-button')), findsNothing);
    expect(
      find.text('Changed: Declaration date, Total hives, Breakdown by apiary'),
      findsNWidgets(7),
    );
  });

  testWidgets('Try again shows that it is loading again (#1077)', (
    tester,
  ) async {
    var reads = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          stockDeclarationsStreamProvider.overrideWith(
            (ref) => reads++ == 0
                ? Stream<List<StockDeclaration>>.error(StateError('boom'))
                : StreamController<List<StockDeclaration>>().stream,
          ),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: kSupportedLocales,
          home: StockDeclarationDetailScreen(declarationId: 'd1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('load-error-retry')));
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const Key('load-error-retry')), findsNothing);
  });

  testWidgets('an unknown id says so and offers a way back', (tester) async {
    await tester.pumpWidget(_buildScreen('nope'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('stock-declaration-missing')), findsOneWidget);
    expect(
      find.byKey(const Key('stock-declaration-detail-back-button')),
      findsOneWidget,
    );
  });
}
