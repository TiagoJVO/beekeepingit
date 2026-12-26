import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:http/http.dart' as http;
import 'package:openid_client/openid_client.dart';

import 'auth_platform.dart';

/// Where refresh tokens of signed-out sessions wait until the provider has
/// confirmed their revocation (#830).
///
/// Deliberately NOT one of `kPerUserPrefsKeys`: those are forgotten at
/// sign-out, and this record exists precisely to outlive it. It holds nothing
/// that names a user — only opaque tokens and a sign-out time.
const kPendingRevocationsKey = 'bk.pending_revocations';

/// How long an unconfirmed token is kept for retrying. The provider's own
/// `refresh_token_validity` (`days=30`, authentik blueprint): a token issued
/// before sign-out is certainly dead this long after it, so keeping it any
/// longer could achieve nothing.
const kPendingRevocationMaxAge = Duration(days: 30);

/// Revokes the refresh tokens of signed-out sessions, retrying across restarts
/// until the provider confirms (#830, NFR-SEC-1).
///
/// **Why a signed-out token is kept at all.** Only the token itself can revoke
/// it, so an offline sign-out that simply deleted it would leave any copy made
/// earlier redeemable for up to 30 days with nothing able to stop it. Keeping
/// it is no wider an exposure than the moment before sign-out — same storage,
/// same device — and it is bounded: nothing here ever restores a session from
/// it, it goes the moment the provider confirms, and it is dropped after
/// [kPendingRevocationMaxAge] regardless. Design note: auth.md §8.18.
class TokenRevocationQueue {
  TokenRevocationQueue({
    required this.platform,
    required this.clientId,
    required this.issuer,
    required this.timeout,
    this.httpClient,
  });

  final AuthPlatform platform;
  final String clientId;
  final Future<Issuer> Function() issuer;

  /// Bounds discovery and, separately, the revocation requests.
  final Duration timeout;
  final http.Client? httpClient;

  bool get isEmpty => _read().isEmpty;

  bool contains(String token) => _read().containsKey(token);

  /// Records [tokens] as owing a revocation. Synchronous and network-free, so
  /// it can run before the session's own copy is deleted.
  void add(Iterable<String> tokens) {
    final pending = _read();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final token in tokens) {
      if (token.isNotEmpty) pending.putIfAbsent(token, () => now);
    }
    _write(pending);
  }

  /// Attempts every pending revocation once. Never throws: whatever could not
  /// be confirmed simply stays pending for the next attempt.
  Future<void> flush() async {
    final tokens = _read().keys.toList();
    if (tokens.isEmpty) {
      // Clears a record left with nothing but expired or unreadable entries.
      _write({});
      return;
    }
    try {
      final endpoint = (await issuer().timeout(timeout))
          .metadata
          .revocationEndpoint;
      if (endpoint == null) {
        // This provider cannot revoke, so keeping the tokens buys nothing.
        _remove(tokens);
        return;
      }
      final client = httpClient ?? http.Client();
      try {
        await Future.wait([
          for (final token in tokens) _revoke(client, endpoint, token),
        ]);
      } finally {
        if (httpClient == null) client.close();
      }
    } on Exception catch (e, st) {
      developer.log(
        'refresh-token revocation deferred — provider unreachable',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
    }
  }

  /// One RFC 7009 request, built by hand rather than with openid_client's
  /// `Credential.revoke()`, which could never work from a browser: seeing
  /// `client_secret_basic` in the discovery document it adds an
  /// `Authorization` header, that forces a CORS preflight, and authentik's
  /// revoke view answers preflights without CORS headers — so the browser
  /// never sent the POST. Identifying this public client in the form body
  /// keeps it a "simple" request, which needs no preflight.
  Future<void> _revoke(http.Client client, Uri endpoint, String token) async {
    try {
      final response = await client
          .post(
            endpoint,
            body: {
              'client_id': clientId,
              'token': token,
              'token_type_hint': 'refresh_token',
            },
          )
          .timeout(timeout);
      // 200 also covers "no such token" (RFC 7009 §2.2). Anything else is not
      // a confirmation.
      if (response.statusCode == 200) {
        _remove([token]);
        return;
      }
      developer.log(
        'refresh-token revocation not confirmed: HTTP ${response.statusCode}',
        name: 'auth',
      );
    } on Exception catch (e, st) {
      developer.log(
        'refresh-token revocation failed — will retry',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
    }
  }

  void _remove(Iterable<String> tokens) {
    final pending = _read();
    tokens.forEach(pending.remove);
    _write(pending);
  }

  /// Entries the browser refused to store. Kept for this page's lifetime, so a
  /// full or blocked localStorage costs the retry after a restart, not the
  /// revocation itself.
  final Map<String, int> _unstored = {};

  /// Token → sign-out time (epoch ms). Re-read from storage on every use, so
  /// an entry added while a flush is awaiting is never overwritten.
  Map<String, int> _read() {
    final oldest = DateTime.now()
        .subtract(kPendingRevocationMaxAge)
        .millisecondsSinceEpoch;
    Object? stored;
    try {
      stored = jsonDecode(platform.readLocal(kPendingRevocationsKey) ?? '{}');
    } on Object catch (e) {
      // Unreadable record, or storage refused (a raw JS object, not an
      // Exception). An Error is still a bug or an unsupported target.
      if (e is Error) rethrow;
    }
    return {
      if (stored is Map<String, dynamic>)
        for (final MapEntry(:key, :value) in stored.entries)
          if (value is int && value > oldest) key: value,
      ..._unstored,
    };
  }

  void _write(Map<String, int> pending) {
    _unstored.clear();
    try {
      if (pending.isEmpty) {
        platform.removeLocal(kPendingRevocationsKey);
      } else {
        platform.writeLocal(kPendingRevocationsKey, jsonEncode(pending));
      }
    } on Object catch (e, st) {
      if (e is Error) rethrow;
      _unstored.addAll(pending);
      developer.log(
        'pending revocations could not be stored — kept in memory only',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
    }
  }
}
