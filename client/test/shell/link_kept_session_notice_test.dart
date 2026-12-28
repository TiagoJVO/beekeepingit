import 'dart:convert';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/widgets/field_action_button.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/link_kept_session_notice.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// An unsigned JWT with [claims] as its payload.
String _jwt(Object claims) {
  final payload = base64Url.encode(utf8.encode(jsonEncode(claims)));
  return 'a.${payload.replaceAll('=', '')}.sig';
}

class _Auth extends AuthController {
  _Auth(this.idToken);

  /// Null for nobody signed in.
  final String? idToken;
  int logouts = 0;

  @override
  Future<AuthSession?> build() async => idToken == null
      ? null
      : AuthSession(
          accessToken: 'tok',
          refreshToken: 'refresh',
          idToken: idToken!,
          expiresAt: DateTime(2100),
        );

  @override
  Future<void> logout() async => logouts++;
}

const _email = 'ana@example.test';

const _words = {
  'en': (
    'You are signed in as $_email',
    'You are already signed in',
    'The link you opened did not change the account in use here. To use '
        'another account, sign out and then sign in with it.',
    'Signing out deletes from this device the changes that were not sent yet.',
    'Continue',
    'Sign out',
  ),
  'pt': (
    'Tem a sessão iniciada como $_email',
    'Já tem a sessão iniciada',
    'A ligação que abriu não mudou a conta em uso aqui. Para usar outra '
        'conta, termine a sessão e inicie sessão com essa conta.',
    'Terminar a sessão apaga deste dispositivo as alterações que ainda não '
        'foram enviadas.',
    'Continuar',
    'Terminar sessão',
  ),
};

void main() {
  late _Auth auth;

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    String language = 'en',
    String? idToken = '',
    Size window = const Size(360, 640),
    double textScale = 1,
    VoidCallback? onTap,
  }) async {
    auth = _Auth(idToken == '' ? _jwt({'email': _email}) : idToken);
    final container = ProviderContainer(
      overrides: [authControllerProvider.overrideWith(() => auth)],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: LinkKeptSessionNotice(child: child!),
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
    return container;
  }

  Future<void> keep(WidgetTester tester, ProviderContainer container) async {
    container.read(linkKeptSessionProvider.notifier).state = true;
    await tester.pumpAndSettle();
  }

  for (final MapEntry(key: language, value: words) in _words.entries) {
    final (title, _, body, unsent, goOn, signOut) = words;
    testWidgets('$language: names the account in use, over the app, and is '
        'announced (#1116)', (tester) async {
      final semantics = tester.ensureSemantics();
      final container = await pump(tester, language: language);
      expect(find.text(title), findsNothing);

      await keep(tester, container);

      expect(find.text(title), findsOneWidget);
      expect(find.text(body), findsOneWidget);
      expect(find.text(unsent), findsOneWidget);
      expect(find.widgetWithText(PrimaryActionButton, goOn), findsOneWidget);
      expect(
        find.widgetWithText(SecondaryActionButton, signOut),
        findsOneWidget,
      );
      // The title is a heading of its own, and each paragraph is read apart.
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(label: title, isLiveRegion: true, isHeader: true),
      );
      for (final paragraph in [body, unsent]) {
        expect(
          tester.getSemantics(find.text(paragraph)),
          isSemantics(label: paragraph, isLiveRegion: false, isHeader: false),
        );
      }
      expect(find.semantics.byLabel('behind'), findsNothing);
      semantics.dispose();
    });

    testWidgets('$language: an account with no name is not named', (
      tester,
    ) async {
      final container = await pump(
        tester,
        language: language,
        idToken: 'unreadable',
      );

      await keep(tester, container);

      expect(find.text(words.$2), findsOneWidget);
    });

    testWidgets('$language: fits 320 px in large text, with both buttons at '
        'least 56 high', (tester) async {
      final container = await pump(
        tester,
        language: language,
        window: const Size(320, 640),
        textScale: 2,
      );

      await keep(tester, container);

      expect(tester.takeException(), isNull);
      for (final button in [
        find.byType(FilledButton),
        find.byType(OutlinedButton),
      ]) {
        expect(tester.getSize(button).height, greaterThanOrEqualTo(56));
      }
    });
  }

  testWidgets('what is behind takes no tap and no focus, and keeps what was '
      'typed', (tester) async {
    var taps = 0;
    final container = await pump(tester, onTap: () => taps++);
    await tester.enterText(find.byType(TextField), 'half typed');

    await keep(tester, container);
    await tester.tap(find.text('behind'), warnIfMissed: false);

    expect(taps, 0);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(find.text('half typed'), findsOneWidget);
    // The focus starts on the notice, not on the app below it.
    final focused = FocusManager.instance.primaryFocus!.context!;
    expect(
      focused.findAncestorWidgetOfExactType<LinkKeptSessionNotice>(),
      isNotNull,
    );
    expect(focused.findAncestorWidgetOfExactType<Scaffold>(), isNull);
  });

  testWidgets('"Continue" closes it and stays signed in', (tester) async {
    final container = await pump(tester);
    final session = container.read(authControllerProvider).value;
    await keep(tester, container);

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(find.text(_words['en']!.$1), findsNothing);
    expect(container.read(linkKeptSessionProvider), isFalse);
    expect(auth.logouts, 0);
    expect(container.read(authControllerProvider).value, same(session));
  });

  testWidgets('"Sign out" signs out once', (tester) async {
    final container = await pump(tester);
    await keep(tester, container);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(auth.logouts, 1);
  });

  testWidgets('signed out, nothing is shown', (tester) async {
    final container = await pump(tester, idToken: null);

    await keep(tester, container);

    expect(find.byType(PrimaryActionButton), findsNothing);
  });
}
