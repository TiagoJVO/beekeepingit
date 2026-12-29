import 'dart:async';
import 'dart:convert';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/core/storage/local_prefs.dart';
import 'package:beekeepingit_client/core/sync/powersync_service.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:beekeepingit_client/features/profile/profile_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../core/auth/auth_controller_test.dart'
    show FakeAuthPlatform, fakeIssuer;

/// The organization and profile snapshots live in storage every tab shares, so
/// an answer that arrives late must not touch another person's (#1124).
class _Prefs implements LocalPrefs {
  final values = <String, String>{};

  @override
  String? read(String key) => values[key];

  @override
  void write(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);
}

String _idTokenFor(String subject) {
  String segment(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${segment({'alg': 'none'})}.${segment({'sub': subject})}.sig';
}

const _at = '2026-01-01T00:00:00.000Z';

http.Response _json(int status, Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

http.Response _found(String id) =>
    _json(200, {'id': id, 'name': id, 'created_at': _at, 'updated_at': _at});

http.Response _none() =>
    _json(404, {'code': 'resource.not_found', 'title': 'Not found'});

void main() {
  late _Prefs prefs;
  late FakeAuthPlatform platform;
  late ProviderContainer container;
  // What the next API request waits for.
  late Completer<http.Response> answer;

  setUp(() async {
    prefs = _Prefs();
    answer = Completer();
    platform = FakeAuthPlatform(
      initialUri: Uri.parse('https://app.example/?code=c&state=s'),
    )..writeSession('bk.oauth_state', 's');
    platform.writeSession('bk.pkce_verifier', 'v');
    final api = MockClient((request) => answer.future);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        oidcIssuerProvider.overrideWith((ref) async => fakeIssuer()),
        authControllerProvider.overrideWith(
          () => AuthController(
            platform: platform,
            localPrefs: prefs,
            httpClient: MockClient(
              (request) async => http.Response(
                jsonEncode({
                  'access_token': 'access',
                  'refresh_token': 'refresh',
                  'id_token': _idTokenFor('a'),
                  'expires_in': 3600,
                  'token_type': 'Bearer',
                }),
                200,
                headers: {'content-type': 'application/json'},
                request: request,
              ),
            ),
          ),
        ),
        localPrefsProvider.overrideWithValue(prefs),
        apiClientProvider.overrideWith(
          (ref) => ApiClient(ref, httpClient: api),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authControllerProvider.future);
  });

  OrganizationRepository organizations() =>
      container.read(organizationRepositoryProvider);

  /// Sends [ask], runs [meanwhile], then answers with [response].
  Future<void> late(
    Future<Object?> Function() ask,
    void Function() meanwhile,
    http.Response response,
  ) async {
    final asked = ask().then<void>((_) {}, onError: (_) {});
    await pumpEventQueue();
    meanwhile();
    answer.complete(response);
    await asked;
  }

  /// Another tab signs [subject] in, and fetches what is theirs.
  void signedInElsewhere() {
    platform.writeLocal('bk.id_token', _idTokenFor('b'));
    prefs.values
      ..[kOrganizationCacheKey] = 'theirs'
      ..[kOrganizationCacheOwnerKey] = 'b'
      ..[kProfileCacheKey] = 'theirs'
      ..[kProfileCacheOwnerKey] = 'b';
  }

  void signedOut() {
    platform.removeLocal('bk.id_token');
    platform.removeLocal('bk.refresh_token');
    clearPerUserPrefs(prefs);
  }

  final current = Organization(
    id: 'org-a',
    name: 'Old',
    address: '',
    createdBy: 'a',
    role: 'admin',
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
  final requests = <(String, Future<Object?> Function(), http.Response)>[
    ('organization', () => organizations().fetchMine(), _found('org-a')),
    ('"no organization"', () => organizations().fetchMine(), _none()),
    (
      'created organization',
      () => organizations().create(name: 'A'),
      _found('org-a'),
    ),
    (
      'saved organization',
      () => organizations().updateDetails(
        current,
        name: 'New',
        address: '',
        registrationNumber: '',
      ),
      _found('org-a'),
    ),
    (
      'profile',
      () => container.read(profileRepositoryProvider).fetch(),
      _json(200, {'id': 'a', 'created_at': _at, 'updated_at': _at}),
    ),
  ];

  for (final (what, ask, response) in requests) {
    test('a late $what leaves the next person\'s snapshots alone', () async {
      Map<String, String>? theirs;
      await late(ask, () {
        signedInElsewhere();
        theirs = {...prefs.values};
      }, response);

      expect(prefs.values, theirs);
    });

    test('a late $what after a sign-out writes nothing', () async {
      await late(ask, signedOut, response);

      expect(prefs.values[kOrganizationCacheKey], isNull);
      expect(prefs.values[kProfileCacheKey], isNull);
    });
  }

  test('for the same person, the answer is cached with its owner, and "no '
      'organization" removes both', () async {
    await late(() => organizations().fetchMine(), () {}, _found('org-a'));
    expect(prefs.values[kOrganizationCacheOwnerKey], 'a');

    answer = Completer();
    await late(() => organizations().fetchMine(), () {}, _none());
    expect(prefs.values[kOrganizationCacheKey], isNull);
    expect(prefs.values[kOrganizationCacheOwnerKey], isNull);
  });

  test('a snapshot cached before owners were recorded is served offline to the '
      'person of the store', () async {
    prefs.values[kLocalStoreSubjectKey] = 'a';
    prefs.values[kOrganizationCacheKey] = jsonEncode({
      'id': 'org-a',
      'created_at': _at,
      'updated_at': _at,
    });
    final asked = organizations().fetchMine();
    await pumpEventQueue();
    answer.completeError(http.ClientException('offline'));

    final organization = await asked;

    expect(organization.id, 'org-a');
    expect(organization.fromCache, isTrue);
  });
}
