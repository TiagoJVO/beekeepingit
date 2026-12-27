import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/auth/auth_platform.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/local_data_purge.dart';
import 'package:beekeepingit_client/core/sync/local_store.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The first sign-in (#1073): `GET /v1/profile` creates the user, so an
/// organization request that arrives before it answers "no organization".
class _FakeLocalPrefs implements LocalPrefs {
  final Map<String, String> _store = {};

  @override
  String? read(String key) => _store[key];

  @override
  void write(String key, String value) => _store[key] = value;

  @override
  void remove(String key) => _store.remove(key);
}

class _FakeAuthPlatform implements AuthPlatform {
  final Map<String, String> _session = {};

  @override
  String? readSession(String key) => _session[key];

  @override
  void writeSession(String key, String value) => _session[key] = value;

  @override
  void removeSession(String key) => _session.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeStore implements LocalStoreEngine {
  int clears = 0;

  @override
  Future<void> clear() async => clears++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthController extends AuthController {
  @override
  Future<AuthSession?> build() async => null;

  @override
  Future<String?> accessToken() async => 'tok';
}

http.Response _json(int status, Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _profile() => _json(200, {
  'id': 'user-1',
  'name': 'Ana',
  'email': 'ana@example.com',
  'locale': 'en',
  'profile_complete': true,
  'created_at': '2026-01-01T00:00:00.000Z',
  'updated_at': '2026-01-02T00:00:00.000Z',
});

http.Response _organization() => _json(200, {
  'id': 'org-1',
  'name': 'Serra Apiaries',
  'role': 'user',
  'created_at': '2026-01-01T00:00:00.000Z',
  'updated_at': '2026-01-02T00:00:00.000Z',
});

http.Response _noOrganization() =>
    _json(404, {'code': 'resource.not_found', 'title': 'Not found'});

/// The server: the profile answers when [profile] completes, the organization
/// requests take [organizations] in order.
class _Server {
  _Server(this.organizations);

  final List<http.Response Function()> organizations;
  final profile = Completer<http.Response>();
  int organizationRequests = 0;
  final store = _FakeStore();

  ProviderContainer container() {
    final client = MockClient((req) async {
      // Creating one answers with the same organization.
      if (req.method == 'POST') return _organization();
      if (req.url.path.endsWith('/organizations/me')) {
        return organizations[organizationRequests++]();
      }
      return profile.future;
    });
    final prefs = _FakeLocalPrefs();
    final container = ProviderContainer(
      // No automatic retry: each request here is one the code asked for.
      retry: (_, _) => null,
      overrides: [
        isAuthenticatedProvider.overrideWithValue(true),
        authControllerProvider.overrideWith(() => _FakeAuthController()),
        authPlatformProvider.overrideWithValue(_FakeAuthPlatform()),
        localPrefsProvider.overrideWithValue(prefs),
        localStoreProvider.overrideWith((ref) async => store),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(ref, httpClient: client),
        ),
        profileRepositoryProvider.overrideWith(
          (ref) =>
              ProfileRepository(ref.watch(apiClientProvider), prefs: prefs),
        ),
        organizationRepositoryProvider.overrideWith(
          (ref) => OrganizationRepository(
            ref.watch(apiClientProvider),
            prefs: prefs,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }
}

/// Every answer the organization provider gave, loading states left out.
List<AsyncValue<Organization?>> _answers(ProviderContainer container) {
  final answers = <AsyncValue<Organization?>>[];
  container.listen(organizationProvider, (_, next) {
    if (!next.isLoading) answers.add(next);
  }, fireImmediately: true);
  return answers;
}

/// While the first sign-in waits for the profile, gets an organization in by
/// [arrive], then lets the wait end with [profile]. Returns the answers.
Future<List<AsyncValue<Organization?>>> _arrivesWhileWaiting(
  _Server server,
  Future<void> Function(OrganizationController) arrive,
  http.Response profile, {
  ProviderContainer? container,
}) async {
  container ??= server.container();
  container.listen(profileProvider, (_, _) {});
  final answers = _answers(container);
  await pumpEventQueue();

  await arrive(container.read(organizationProvider.notifier));
  server.profile.complete(profile);
  await pumpEventQueue();

  expect(container.read(organizationProvider).value?.id, 'org-1');
  return answers;
}

Future<void> _create(OrganizationController c) => c.submit(name: 'Serra');

Future<void> _refresh(OrganizationController c) => c.refresh();

http.Response _serverError() => _json(500, {'code': 'internal'});

void main() {
  for (final (how, arrive, organizations) in [
    ('created', _create, [_noOrganization]),
    ('found by a refresh', _refresh, [_noOrganization, _organization]),
  ]) {
    test('$how while waiting, then the profile fails: it stays', () async {
      final server = _Server([...organizations]);
      final answers = await _arrivesWhileWaiting(
        server,
        arrive,
        _serverError(),
      );

      expect(answers.every((a) => a.value != null), isTrue);
    });

    test(
      '$how while waiting, then the profile fails: nothing is erased',
      () async {
        final server = _Server([...organizations]);
        final container = server.container();
        container.listen(membershipLossPurgeProvider, (_, _) {});
        await _arrivesWhileWaiting(
          server,
          arrive,
          _serverError(),
          container: container,
        );

        expect(server.store.clears, 0);
      },
    );

    for (final (second, answer) in [
      ('says none', _noOrganization),
      ('fails', _serverError),
    ]) {
      test(
        '$how while waiting, then the second request $second: it stays',
        () async {
          final server = _Server([...organizations, answer]);
          final answers = await _arrivesWhileWaiting(
            server,
            arrive,
            _profile(),
          );

          expect(server.organizationRequests, organizations.length + 1);
          expect(answers.every((a) => a.value != null), isTrue);
        },
      );
    }
  }

  test('profile still loading: asks again once it is there, and never says '
      '"no organization" in between', () async {
    final server = _Server([_noOrganization, _organization]);
    final container = server.container();
    container.listen(profileProvider, (_, _) {});
    final answers = _answers(container);
    await pumpEventQueue();

    expect(server.organizationRequests, 1);
    expect(answers, isEmpty);

    server.profile.complete(_profile());
    await pumpEventQueue();

    expect(server.organizationRequests, 2);
    expect(answers.map((a) => a.value?.id), ['org-1']);
  });

  test('profile already loaded: one request, no organization', () async {
    final server = _Server([_noOrganization]);
    server.profile.complete(_profile());
    final container = server.container();
    container.listen(profileProvider, (_, _) {});
    await container.read(profileProvider.future);
    final answers = _answers(container);
    await pumpEventQueue();

    expect(server.organizationRequests, 1);
    expect(answers, [const AsyncData<Organization?>(null)]);
  });

  test(
    'organization found at once: one request, no wait for the profile',
    () async {
      final server = _Server([_organization]);
      final container = server.container();
      final answers = _answers(container);
      await pumpEventQueue();

      expect(server.organizationRequests, 1);
      expect(answers.single.value?.id, 'org-1');
    },
  );

  test('profile request fails: "no organization" stands', () async {
    final server = _Server([_noOrganization]);
    final container = server.container();
    container.listen(profileProvider, (_, _) {});
    final answers = _answers(container);
    await pumpEventQueue();

    server.profile.complete(_json(500, {'code': 'internal'}));
    await pumpEventQueue();

    expect(server.organizationRequests, 1);
    expect(answers, [const AsyncData<Organization?>(null)]);
  });

  test('another API error is reported at once, with one request', () async {
    final server = _Server([
      () => _json(500, {'code': 'internal'}),
    ]);
    final container = server.container();
    final answers = _answers(container);
    await pumpEventQueue();

    expect(server.organizationRequests, 1);
    expect(answers.single.error, isA<ApiException>());
  });

  test('a network failure is reported at once, with one request', () async {
    final server = _Server([() => throw http.ClientException('offline')]);
    final container = server.container();
    final answers = _answers(container);
    await pumpEventQueue();

    expect(server.organizationRequests, 1);
    expect(answers.single.error, isA<ApiNetworkException>());
  });

  test('refreshed while waiting for the profile: the abandoned wait neither '
      'asks nor throws', () async {
    final server = _Server([_noOrganization, _organization]);
    final container = server.container();
    container.listen(profileProvider, (_, _) {});
    final answers = _answers(container);
    await pumpEventQueue();

    container.invalidate(organizationProvider);
    await pumpEventQueue();
    server.profile.complete(_profile());
    await pumpEventQueue();

    expect(server.organizationRequests, 2);
    expect(answers.map((a) => a.value?.id).last, 'org-1');
    expect(answers.every((a) => a.value != null), isTrue);
  });
}
