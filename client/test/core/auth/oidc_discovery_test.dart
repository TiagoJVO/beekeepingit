import 'dart:async';

import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _metadata = '''
{
  "issuer": "https://idp.example/application/o/app/",
  "authorization_endpoint": "https://idp.example/authorize",
  "token_endpoint": "https://idp.example/token",
  "end_session_endpoint": "https://idp.example/end-session",
  "response_types_supported": ["code"],
  "subject_types_supported": ["public"],
  "id_token_signing_alg_values_supported": ["RS256"]
}''';

/// With the request set, as a real client does: openid_client reads it.
http.Response _json(
  http.BaseRequest request,
  String body, [
  int status = 200,
]) => http.Response(
  body,
  status,
  request: request,
  headers: {'content-type': 'application/json'},
);

/// Discovery is also how the app learns that the provider cannot be reached
/// (offline sign-out, #830), so every call must be a real request: a cache
/// inside the OIDC library made a second discovery succeed with no network.
void main() {
  final issuer = Uri.parse('https://idp.example/application/o/app/');

  test('asks for the well-known document of the issuer', () async {
    final asked = <Uri>[];
    final client = MockClient((request) async {
      asked.add(request.url);
      return _json(request, _metadata);
    });

    await http.runWithClient(() async {
      final found = await discoverIssuer(issuer);
      expect(found.metadata.endSessionEndpoint.toString(), contains('end-'));
      await discoverIssuer(Uri.parse('https://idp.example/application/o/app'));
    }, () => client);

    const wellKnown =
        'https://idp.example/application/o/app/.well-known/openid-configuration';
    expect(asked.map((u) => u.toString()), [wellKnown, wellKnown]);
  });

  test('a second discovery fails when the provider is unreachable', () async {
    var online = true;
    final client = MockClient((request) async {
      if (!online) throw http.ClientException('offline', request.url);
      return _json(request, _metadata);
    });

    await http.runWithClient(() async {
      await discoverIssuer(issuer);
      online = false;
      await expectLater(discoverIssuer(issuer), throwsA(isA<Exception>()));
    }, () => client);
  });

  test('a discovery that hangs does not hold the next one', () async {
    final never = Completer<http.Response>();
    var calls = 0;
    final client = MockClient((request) {
      calls++;
      return calls == 1
          ? never.future
          : Future.value(_json(request, _metadata));
    });

    await http.runWithClient(() async {
      unawaited(discoverIssuer(issuer).then((_) {}, onError: (_) {}));
      final found = await discoverIssuer(issuer)
          .timeout(const Duration(seconds: 2));
      expect(found.metadata.issuer, issuer);
    }, () => client);
    expect(calls, 2);
  });

  test('every bad answer is an Exception, so callers can catch it', () async {
    final answers = <http.Response Function(http.BaseRequest)>[
      (r) => _json(r, '{"error":"nope"}', 500),
      (r) =>
          http.Response('<html>Sign in to the Wi-Fi</html>', 200, request: r),
      (r) => _json(r, '["not", "an", "object"]'),
      (r) => _json(r, 'not json'),
      // A proxy's own JSON, or a document with no endpoints to use.
      (r) => _json(r, '{"error":"temporarily_unavailable"}'),
      (r) => _json(r, '{"status":"login"}'),
      (r) => _json(r, '{"issuer":"https://idp.example/","jwks_uri":123}'),
    ];
    for (final answer in answers) {
      await http.runWithClient(
        () => expectLater(discoverIssuer(issuer), throwsA(isA<Exception>())),
        () => MockClient((request) async => answer(request)),
      );
    }
  });

  test('the provider discovers afresh after it is invalidated', () async {
    var online = true;
    final client = MockClient((request) async {
      if (!online) throw http.ClientException('offline', request.url);
      return _json(request, _metadata);
    });

    await http.runWithClient(() async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(oidcIssuerProvider.future);

      online = false;
      container.invalidate(oidcIssuerProvider);
      await expectLater(
        container.read(oidcIssuerProvider.future),
        throwsA(isA<Exception>()),
      );
    }, () => client);
  });
}
