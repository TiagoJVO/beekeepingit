// "Try again" re-runs what actually failed, and nothing that works (#1077).

import 'dart:async';

import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/sync/retry_load.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('re-runs a failed upstream of the failed stream', (tester) async {
    var repositoryBuilds = 0;
    var broken = true;
    final repository = FutureProvider<String>((ref) async {
      repositoryBuilds++;
      if (broken) throw Exception('database is locked');
      return 'repository';
    }, retry: localReadRetry);
    final stream = StreamProvider<String>((ref) async* {
      yield await ref.watch(repository.future);
    }, retry: localReadRetry);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => ref
                .watch(stream)
                .when(
                  skipLoadingOnRefresh: false,
                  loading: () => const Text('loading'),
                  error: (_, _) => TextButton(
                    onPressed: () => retryLoad(ref, [repository, stream]),
                    child: const Text('retry'),
                  ),
                  data: (value) => Text(value),
                ),
          ),
        ),
      ),
    );
    // Three short tries (200, 400, 800 ms) each for the repository and the
    // stream over it, then the error shows.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('retry'), findsOneWidget);
    expect(repositoryBuilds, 4);

    broken = false;
    await tester.tap(find.text('retry'));
    await tester.pumpAndSettle();

    expect(find.text('repository'), findsOneWidget);
    expect(repositoryBuilds, 5);
  });

  testWidgets('never reopens a sync engine that has no error', (tester) async {
    var builds = 0;
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          powerSyncProvider.overrideWith((ref) {
            builds++;
            return Completer<PowerSyncSession>().future;
          }),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            widgetRef = ref;
            ref.watch(powerSyncProvider);
            return const SizedBox();
          },
        ),
      ),
    );

    retryLoad(widgetRef, const []);
    await tester.pump();

    expect(builds, 1);
  });

  test('an Error is not retried', () {
    expect(localReadRetry(0, StateError('bug')), isNull);
    expect(localReadRetry(3, Exception()), isNull);
    expect(localReadRetry(0, Exception()), const Duration(milliseconds: 200));
  });
}
