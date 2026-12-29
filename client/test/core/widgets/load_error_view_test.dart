// The one view for a failed load (#1077, FR-UX-1, FR-AX-1).

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/widgets/load_error_view.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/a11y_matchers.dart';

Widget _app(Widget child, {double textScale = 1}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  builder: (context, app) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(textScaler: TextScaler.linear(textScale)),
    child: app!,
  ),
  home: Scaffold(body: child),
);

const _message = 'Could not load apiaries.';

void main() {
  testWidgets('shows the message and the reason, and never the error text', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      _app(
        LoadErrorView(
          message: _message,
          error: const ApiNetworkException('SocketException'),
          onRetry: () => retries++,
        ),
      ),
    );

    expect(find.text(_message), findsOneWidget);
    expect(
      find.text('No connection to the server. Check your internet connection.'),
      findsOneWidget,
    );
    expect(find.textContaining('SocketException'), findsNothing);
    await tester.tap(find.text('Try again'));
    expect(retries, 1);
  });

  testWidgets('a local failure gives no reason', (tester) async {
    await tester.pumpWidget(
      _app(
        LoadErrorView(
          message: _message,
          error: StateError('database is locked'),
          onRetry: () {},
        ),
      ),
    );

    expect(find.textContaining('database is locked'), findsNothing);
    expect(find.textContaining('Something went wrong'), findsNothing);
  });

  testWidgets('the message is a live region and the button is outside it', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(LoadErrorView(message: _message, onRetry: () {})),
    );

    expectLiveRegion(tester, find.text(_message));
    final button = tester.getSemantics(find.text('Try again'));
    expect(button.getSemanticsData().flagsCollection.isLiveRegion, isFalse);
    expect(button.label, 'Try again');
    expectMinTapTarget(tester, find.byKey(const Key('load-error-retry')));
    handle.dispose();
  });

  testWidgets('scrolls rather than overflows at 200% text', (tester) async {
    useViewport(tester, size: const Size(375, 300));
    await tester.pumpWidget(
      _app(
        LoadErrorView(
          message: _message,
          error: const ApiNetworkException('x'),
          onRetry: () {},
        ),
        textScale: 2,
      ),
    );

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Try again'));
  });
}
