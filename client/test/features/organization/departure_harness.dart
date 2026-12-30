import 'dart:convert';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/core/sync/unsent_changes.dart';
import 'package:beekeepingit_client/features/organization/departure_screen.dart';
import 'package:beekeepingit_client/features/organization/invitation_cards.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/sync/sync_rejected_repository.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations.dart';
import 'package:beekeepingit_client/shell/sync_status.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/fake_local_prefs.dart';

class _Auth extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'token';
}

Map<String, dynamic> organizationBody(String id, String name) => {
  'id': id,
  'name': name,
  'role': 'admin',
  'created_at': '2026-01-01T00:00:00Z',
  'updated_at': '2026-01-01T00:00:00Z',
};

/// The organizations service as the departure screens see it.
class FakeServer {
  /// Where the person is, or null.
  (String, String)? organization = ('org-1', 'Melargil');
  String outcome = 'leave';
  List<(String, String)> invitations = [];
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];

  /// Answers a path ending in the key in place of the server.
  final answers = <String, Future<http.Response> Function()>{};

  /// Every request fails to arrive.
  bool offline = false;

  /// The write happens, and its answer is lost.
  bool loseAnswer = false;

  static http.Response problem(int status, String code) =>
      http.Response(jsonEncode({'code': code}), status);

  http.Response _json(Object body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path.replaceFirst(RegExp(r'^.*/v1'), '');
    requests.add('${request.method} $path');
    if (request.body.isNotEmpty) {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
    }
    if (offline) throw http.ClientException('offline');
    for (final MapEntry(key: end, value: answer) in answers.entries) {
      if (path.endsWith(end)) return answer();
    }
    if (path == '/organizations/me') {
      final current = organization;
      return current == null
          ? problem(404, 'resource.not_found')
          : _json(organizationBody(current.$1, current.$2));
    }
    if (path == '/organizations/me/invitations') {
      return _json({
        'data': [
          for (final (id, name) in invitations)
            {
              'id': id,
              'organization_name': name,
              'role': 'user',
              'created_at': '2026-01-01T00:00:00Z',
            },
        ],
        'page': {'limit': 50},
      });
    }
    if (path.endsWith('/leave-check')) {
      return _json({'outcome': outcome, 'member_count': 2});
    }
    if (path.endsWith('/leave')) {
      organization = null;
      if (loseAnswer) throw http.ClientException('lost');
      return http.Response('', 204);
    }
    if (path.endsWith('/accept')) {
      final id = path.split('/').reversed.elementAt(1);
      final name = invitations.firstWhere((i) => i.$1 == id).$2;
      organization = ('org-2', name);
      invitations = [];
      if (loseAnswer) throw http.ClientException('lost');
      return _json(organizationBody('org-2', name));
    }
    return problem(404, 'resource.not_found');
  }
}

/// What the screens read from the local store.
class FakeStore {
  UnsentChanges changes = const UnsentChanges();
  bool unreadable = false;
  int reads = 0;
  int syncs = 0;

  Future<UnsentChanges> read() async {
    reads++;
    if (unreadable) throw Exception('no store');
    return changes;
  }
}

class Harness {
  Harness({FakeServer? server, FakeStore? store})
    : server = server ?? FakeServer(),
      store = store ?? FakeStore();

  final FakeServer server;
  final FakeStore store;
  final prefs = FakeLocalPrefs();
  late final ProviderContainer container;
  late final GoRouter router;

  String get location => router.routerDelegate.currentConfiguration.uri.path;

  Future<void> pump(
    WidgetTester tester, {
    String location = '/organization/leave',
    Locale locale = const Locale('en', 'GB'),
    double textScale = 1,
  }) async {
    final client = MockClient(server.handle);
    container = ProviderContainer(
      overrides: [
        authControllerProvider.overrideWith(_Auth.new),
        isAuthenticatedProvider.overrideWithValue(true),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(ref, httpClient: client),
        ),
        localPrefsProvider.overrideWithValue(prefs),
        unsentChangesReaderProvider.overrideWithValue(store.read),
        syncNeedsFixCountProvider.overrideWith((ref) => Stream.value(0)),
        syncNowProvider.overrideWithValue(() async => store.syncs++),
      ],
    );
    addTearDown(container.dispose);
    Widget page(String text) => Scaffold(body: Text(text));
    router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(path: '/account', builder: (_, _) => page('account screen')),
        GoRoute(path: '/home', builder: (_, _) => page('home screen')),
        GoRoute(
          path: '/cards',
          builder: (_, _) => const Scaffold(
            body: SingleChildScrollView(child: InvitationCards(member: false)),
          ),
        ),
        GoRoute(
          path: '/member-cards',
          builder: (_, _) => const Scaffold(
            body: SingleChildScrollView(child: InvitationCards(member: true)),
          ),
        ),
        GoRoute(
          path: '/organization/new',
          builder: (_, _) => page('new organisation screen'),
        ),
        GoRoute(
          path: '/organization/leave',
          builder: (_, _) => const DepartureScreen(),
        ),
        GoRoute(
          path: '/organization/invitations/:id',
          builder: (_, state) =>
              DepartureScreen(invitationId: state.pathParameters['id']),
        ),
        GoRoute(
          path: '/organization/members',
          builder: (_, _) => page('members screen'),
        ),
        GoRoute(
          path: '/organization/export',
          builder: (_, _) => page('export screen'),
        ),
        GoRoute(
          path: '/sync-needs-fix',
          builder: (_, _) => page('needs fix screen'),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    );
    // The organization is what the screens start from, as behind the router,
    // which also takes a person without one to onboarding.
    container.listen(organizationProvider, (_, next) {
      if (next.hasValue &&
          next.value == null &&
          this.location.startsWith('/organization/leave')) {
        router.go('/organization/new');
      }
    });
    await tester.pumpAndSettle();
  }

  Organization? get organization => container.read(organizationProvider).value;

  String? get cached => prefs.read(kOrganizationCacheKey);
}
