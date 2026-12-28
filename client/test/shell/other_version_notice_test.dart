import 'dart:async';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/sync/data_version_lock.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/other_version_notice.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../core/sync/fake_data_locks.dart';

class _Auth extends AuthController {
  _Auth(this.signedIn);

  final bool signedIn;

  @override
  Future<AuthSession?> build() async => signedIn
      ? AuthSession(
          accessToken: 'tok',
          refreshToken: 'refresh',
          idToken: 'id',
          expiresAt: DateTime(2100),
        )
      : null;
}

const _words = {
  'en': (
    'Close the other tabs to continue',
    'Another tab or window has a different version of BeekeepingIT open. '
        'Save what you are doing there and close it, or reload this tab. This '
        'tab then opens by itself. Changes you already saved are safe on this '
        'device.',
  ),
  'pt': (
    'Feche os outros separadores para continuar',
    'Há outro separador ou janela com uma versão diferente do BeekeepingIT. '
        'Guarde o que estiver a fazer lá e feche-o, ou recarregue este '
        'separador. Depois, este abre sozinho. As alterações que já guardou '
        'estão seguras neste dispositivo.',
  ),
};

/// Lets the gate's look at the locks run: the test clock is fake.
Future<void> _enter(WidgetTester tester, DataVersionGate gate) async {
  unawaited(gate.enter());
  await tester.pump(const Duration(milliseconds: 1));
  await tester.pumpAndSettle();
}

void main() {
  Future<DataVersionGate> pump(
    WidgetTester tester, {
    String language = 'en',
    bool signedIn = true,
    Size window = const Size(360, 640),
    VoidCallback? onTap,
  }) async {
    final origin = FakeOrigin();
    await FakeTab(origin).hold('bk-data-old');
    final gate = DataVersionGate(FakeTab(origin), version: 'new');
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(() => _Auth(signedIn)),
          dataVersionGateProvider.overrideWith((ref) {
            ref.onDispose(gate.dispose);
            return gate;
          }),
        ],
        child: MaterialApp(
          locale: Locale(language),
          // As on the web, where an arrow key scrolls.
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.arrowDown): ScrollIntent(
              direction: AxisDirection.down,
            ),
          },
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: OtherVersionNotice(child: child!),
          ),
          home: Scaffold(
            body: Column(
              children: [
                const TextField(),
                TextButton(onPressed: onTap, child: const Text('behind')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return gate;
  }

  for (final MapEntry(key: language, value: (title, body)) in _words.entries) {
    testWidgets('$language: says to close the other tabs, over the app, in '
        'large text (#1067)', (tester) async {
      final semantics = tester.ensureSemantics();
      final gate = await pump(tester, language: language);
      expect(find.text(title), findsNothing);

      await _enter(tester, gate);

      expect(find.text(title), findsOneWidget);
      expect(find.text(body), findsOneWidget);
      expect(tester.takeException(), isNull);
      // The title is a heading of its own, and the body is read apart.
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(label: title, isLiveRegion: true, isHeader: true),
      );
      expect(
        tester.getSemantics(find.text(body)),
        isSemantics(label: body, isLiveRegion: false, isHeader: false),
      );
      expect(find.semantics.byLabel('behind'), findsNothing);
      // The retry timer.
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
    });
  }

  testWidgets('what is behind takes no tap and no focus, and keeps what was '
      'typed', (tester) async {
    var taps = 0;
    final gate = await pump(tester, onTap: () => taps++);
    await tester.enterText(find.byType(TextField), 'half typed');

    await _enter(tester, gate);
    await tester.tap(find.text('behind'), warnIfMissed: false);

    expect(taps, 0);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(find.text('half typed'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('in a short window, the keyboard scrolls the message', (
    tester,
  ) async {
    final gate = await pump(tester, window: const Size(360, 300));
    await _enter(tester, gate);
    final scroll = tester.state<ScrollableState>(
      find.ancestor(
        of: find.text(_words['en']!.$1),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scroll.position.pixels, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    expect(scroll.position.pixels, greaterThan(0));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('signed out, nothing is shown', (tester) async {
    final gate = await pump(tester, signedIn: false);
    await _enter(tester, gate);

    expect(find.text(_words['en']!.$1), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
