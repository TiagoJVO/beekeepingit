import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:http/http.dart' as http;
import 'package:openid_client/openid_client.dart';

import '../config/app_config.dart';
import '../diagnostics/log.dart';
import '../storage/local_prefs.dart';
import '../sync/connectivity_signal.dart';
import '../sync/local_store.dart';
import '../sync/local_store_owner.dart';
import '../sync/powersync_service.dart';
import 'abort_after_client.dart';
import 'auth_platform.dart';
import 'pkce.dart';
import 'token_revocation.dart';

/// Authorize-request parameter naming the upstream identity provider to
/// federate to (#363, FR-ONB-1). Part of the frozen client contract —
/// docs/architecture/oidc-integration.md §7. See [AuthController.login].
const kIdpHintParam = 'beekeepingit_idp';

/// The [kIdpHintParam] value for Google (#363) — the slug of the federation
/// source declared in the Authentik blueprint. Kept as a named constant so the
/// login screen never spells the slug inline.
const kIdpHintGoogle = 'google';

/// Parameter carrying the pending authorize request on the provider's
/// account-creation entry point (#647, FR-ONB-1), so enrolment finishes back
/// in the app instead of dead-ending on the provider's own user page. Part of
/// the frozen client contract — docs/architecture/oidc-integration.md §7. See
/// [AuthController.register].
const kRegistrationReturnParam = 'next';

/// Parameter carrying the end-session request on [AppConfig.oidcSignOutViaPath]
/// (#958). See [AuthController.logout].
const kSignOutNextParam = 'next';

/// The provider's self-service **account-creation** entry point (#647) —
/// [AppConfig.oidcRegistrationUrl], read through a provider so tests (and a
/// future runtime-configured deployment) can substitute it. Empty means this
/// deployment has no self-service enrolment, and the login screen then offers
/// no "Create account" action rather than one that dead-ends.
final registrationUrlProvider = Provider<String>(
  (ref) => AppConfig.oidcRegistrationUrl,
);

const _kVerifier = 'bk.pkce_verifier';
const _kState = 'bk.oauth_state';
const _kRefresh = 'bk.refresh_token';
const _kIdToken = 'bk.id_token';

/// A random id of the sign-in that the stored tokens came from. Written at
/// login and left alone by renewals (#1008).
const _kSignIn = 'bk.sign_in';

/// Bounds OIDC discovery + the refresh-token grant during boot session
/// restore ([AuthController.build]) so a slow/dead link doesn't park the user
/// on a hanging screen (#390) — a [TimeoutException] is not an
/// [OpenIdException], so it falls into the same offline-grace branch as a
/// network/DNS failure. Deliberately NOT applied to [AuthController.login] —
/// that user-initiated flow already surfaces failures via [loginErrorProvider]
/// and a bounded timeout there would just add an artificial delay before the
/// (already-fast) real failure surfaces.
///
/// Also bounds every best-effort step of [AuthController.logout] that runs
/// BEFORE the front-channel redirect (#237): the local-store wipe, discovery,
/// and refresh-token revocation. Each was already documented as best-effort
/// and each was already wrapped in a catch — but a catch only handles a
/// throw, and an unbounded `await` that never completes parks sign-out
/// entirely: no end-session request, no navigation, and a UI still showing the
/// user as signed in. Same "don't park the user on a hanging screen" promise,
/// applied to the other end of the session.
const _kAuthNetworkTimeout = Duration(seconds: 5);

/// How long after a refresh sent the token callers still join it rather than
/// start their own (#889).
const _kRefreshSharedFor = Duration(seconds: 30);

/// Held by the one tab that is redeeming the stored refresh token (#916).
const _kRefreshLock = 'bk.refresh';

/// How long to wait for it before treating the refresh as a network failure,
/// so a frozen tab cannot hang the others.
const _kRefreshLockWait = Duration(seconds: 10);

/// The holder's own limit: a token request still unanswered is aborted.
const _kTokenRequestLimit = Duration(seconds: 60);

/// The longest [leavingForProviderProvider] stays set on a page that is still
/// there, so a navigation that never happens does not lock the sign-in page.
const _kLeavingLimit = Duration(seconds: 20);

/// How long a press on a sign-in action waits for discovery. Shorter than
/// [_kLeavingLimit], so the press ends with the error rather than in silence.
const _kSignInDiscoveryLimit = Duration(seconds: 15);

/// How long a returning code may take to become a session, so the "Signing you
/// in" screen never stays for ever.
const _kExchangeLimit = Duration(seconds: 20);

/// Starts the `state` of the sign-in that replaces a callback this tab did not
/// start (#1105). Such a `state` is never answered with another one, so it
/// cannot loop.
const _kRestartState = 'restart.';

/// Cached OIDC discovery: fetches the provider's `.well-known` document once
/// (its endpoints — authorize, token, end-session, JWKS — are read from here,
/// never hard-coded) and memoizes the resulting [Issuer] for the app's
/// lifetime. Provider-agnostic: swapping the IdP is just changing
/// `--dart-define=OIDC_ISSUER` (docs/architecture/oidc-integration.md §7, D-7).
///
/// Injectable: unit tests override this with a fake [Issuer] built from an
/// in-memory metadata map, so they exercise the real [AuthController] flow
/// without touching the network / `.well-known`.
///
/// `retry: null` (never retry) is deliberate: Riverpod 3's container-level
/// default retry policy would otherwise silently re-attempt a failed
/// discovery fetch up to 10 times with exponential backoff (up to ~1 minute
/// total) *inside* this provider before `oidcIssuerProvider.future` ever
/// rejects — which would make a beekeeper tapping "Sign in" (or the app
/// silently trying to refresh) while offline appear to hang for up to a
/// minute before [AuthController.login]/[AuthController._refresh] ever get a
/// chance to run their own (immediate) offline-friendly fallback. Discovery
/// failures should surface promptly so those callers' own handling — not a
/// generic background-retry policy meant for best-effort data fetches — is
/// what decides how to degrade offline.
final oidcIssuerProvider = FutureProvider<Issuer>((ref) {
  return discoverIssuer(Uri.parse(AppConfig.oidcIssuer));
}, retry: (retryCount, error) => null);

/// Fetches the provider's `.well-known/openid-configuration`, with a real
/// request on every call.
///
/// Not openid_client's `Issuer.discover`: since 0.4.10+2 that keeps every
/// answer, and every request still under way, for the life of the page. The
/// app needs neither. [oidcIssuerProvider] is its cache, and invalidating it
/// must mean asking the provider again: that is how an offline sign-out learns
/// the provider is unreachable and stays in the app (#830), and how a retry
/// avoids waiting for a request that stalled (#237).
///
/// An answer that is not the provider's document fails with an [Exception],
/// which is what every caller catches.
Future<Issuer> discoverIssuer(Uri issuer) async {
  final segments = issuer.pathSegments.toList();
  if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();
  final wellKnown = issuer.replace(
    pathSegments: [...segments, '.well-known', 'openid-configuration'],
  );

  final client = http.Client();
  try {
    final response = await client.get(wellKnown);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw http.ClientException(
        'OIDC discovery answered HTTP ${response.statusCode}',
        wellKnown,
      );
    }
    // A captive portal answers 200 with a page, not the document.
    final Object? document = jsonDecode(response.body);
    if (document is! Map<String, dynamic>) {
      throw const FormatException('OIDC discovery is not a JSON object');
    }
    // Nor is any JSON object the document: without its endpoints a sign-in
    // would fail where nothing catches it, and a pending revocation would be
    // dropped as "this provider cannot revoke" (#830).
    final complete =
        document['issuer'] is String &&
        document['authorization_endpoint'] is String &&
        document['token_endpoint'] is String &&
        document['jwks_uri'] is String?;
    if (!complete) {
      throw const FormatException('OIDC discovery lacks its endpoints');
    }
    return Issuer(OpenIdProviderMetadata.fromJson(document));
  } finally {
    client.close();
  }
}

/// A logged-in session (OIDC tokens). The refresh + id token live in durable
/// `localStorage` (survives a browser restart, #390) — acceptable for the
/// dev/CI skeleton; a hardened BFF/httpOnly-cookie flow is a later concern
/// (auth.md, EPIC-14).
///
/// [idToken] is retained (not just access/refresh) because RP-initiated logout
/// needs it as the `id_token_hint` for the provider's `end_session_endpoint`
/// (docs/architecture/oidc-integration.md §7).
///
/// A restored-but-unrefreshable session (offline boot, #390) is represented
/// by an empty [accessToken] with [isExpired] forced true by construction — a
/// "stale placeholder" ([AuthController._staleSession]) that lets the app
/// open into the local-data shell while [AuthController.accessToken] retries
/// the refresh lazily on each call.
class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.idToken,
    required this.expiresAt,
    this.signIn,
  });

  final String accessToken;
  final String refreshToken;
  final String idToken;
  final DateTime expiresAt;

  /// Which sign-in [refreshToken] belongs to; null if stored before #1008.
  final String? signIn;

  bool get isExpired =>
      DateTime.now().isAfter(expiresAt.subtract(const Duration(seconds: 30)));

  // Value equality (MEDIUM-2): without this, two structurally-identical
  // sessions (e.g. the same one re-persisted by _persist) compare unequal
  // (default identity equality), causing redundant AsyncData emissions/
  // rebuilds for consumers watching authControllerProvider.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AuthSession &&
          runtimeType == other.runtimeType &&
          accessToken == other.accessToken &&
          refreshToken == other.refreshToken &&
          idToken == other.idToken &&
          expiresAt == other.expiresAt &&
          signIn == other.signIn);

  @override
  int get hashCode =>
      Object.hash(accessToken, refreshToken, idToken, expiresAt, signIn);
}

final authControllerProvider =
    AsyncNotifierProvider<AuthController, AuthSession?>(AuthController.new);

/// Whether there is a current session — used by the router to gate routes.
final isAuthenticatedProvider = Provider<bool>((ref) {
  return ref.watch(authControllerProvider).value != null;
});

/// Non-null when the most recent [AuthController.login] attempt failed (e.g.
/// OIDC discovery unreachable while tapping "Sign in" offline). Surfaced
/// through state — rather than letting the failure throw into an unhandled
/// zone error with no user feedback — so [LoginScreen] can watch it and show
/// an error message; the button itself is the retry affordance, since every
/// new [AuthController.login] attempt resets this to null first.
final loginErrorProvider = StateProvider<Object?>((ref) => null);

/// True while a signed-out session's refresh token is still waiting for the
/// provider to confirm its revocation (#830) — an offline sign-out, typically.
/// [LoginScreen] says so rather than implying the sign-out was complete.
final revocationPendingProvider = StateProvider<bool>((ref) => false);

/// Why the browser is on its way to the provider.
enum Leaving {
  signingOut,

  /// In place of a callback this tab did not start (#1105).
  restartingSignIn,

  /// A press on one of the sign-in page's actions (#1108).
  signIn,
  googleSignIn,
  createAccount;

  /// Whether it takes over the whole screen. The sign-in page's own actions
  /// show their progress on that page instead.
  bool get takesOverScreen => this == signingOut || this == restartingSignIn;
}

/// Set from a press on a sign-in or sign-out action until the browser has left
/// (#1105, #1106, #1108). No other sign-in may start meanwhile: it would replace
/// that navigation. In memory only.
final leavingForProviderProvider = StateProvider<Leaving?>((ref) => null);

/// Set when a link with a sign-in code opens where a session is already
/// stored, and that session is kept (#1116). In memory only.
final linkKeptSessionProvider = StateProvider<bool>((ref) => false);

/// Drives the OIDC Authorization Code + PKCE flow (auth.md §3.2) for the PWA
/// public client via `package:openid_client` (discovery-driven, so no provider
/// URL scheme lives here — oidc-integration.md §7), entirely client-side (no
/// server session in the skeleton).
class AuthController extends AsyncNotifier<AuthSession?> {
  /// Test-only seams: production always uses the defaults (`createAuthPlatform()`,
  /// the [oidcIssuerProvider]'s real [discoverIssuer], and a real `http.Client`);
  /// unit tests pass a fake [AuthPlatform], override [oidcIssuerProvider] with a
  /// fake [Issuer], and a `package:http/testing.dart` `MockClient` to stub the
  /// token endpoint (via `authControllerProvider.overrideWith(() =>
  /// AuthController(...))`) — no redirect-based web platform, no network.
  ///
  /// [clearLocalStore] is a further test-only seam: production reads the real
  /// [localStoreProvider] (which opens/reuses the on-device PowerSync
  /// database), but unit tests inject a fake so `logout()`'s purge can be
  /// asserted without standing up PowerSync itself.
  AuthController({
    AuthPlatform? platform,
    http.Client? httpClient,
    Future<LocalStoreEngine> Function()? clearLocalStore,
    LocalPrefs? localPrefs,
    Duration? authNetworkTimeout,
    Stream<void>? connectivityRestored,
  }) : _injectedPlatform = platform,
       _http = httpClient,
       _injectedLocalStore = clearLocalStore,
       _injectedLocalPrefs = localPrefs,
       _injectedConnectivityRestored = connectivityRestored,
       _authNetworkTimeout = authNetworkTimeout ?? _kAuthNetworkTimeout;

  final AuthPlatform? _injectedPlatform;
  AuthPlatform? _platform;
  final Future<LocalStoreEngine> Function()? _injectedLocalStore;
  final LocalPrefs? _injectedLocalPrefs;
  LocalPrefs? _prefs;
  final Stream<void>? _injectedConnectivityRestored;

  /// Set for the duration of [logout], and [_sessionEpoch] bumped by it, so
  /// that a token refresh can neither start during a sign-out nor finish after
  /// one and quietly sign the user back in (#830).
  bool _signingOut = false;
  int _sessionEpoch = 0;

  /// The refresh every caller currently shares, and how long ago it sent the
  /// token to the provider (#889). Not running while discovery is pending: that
  /// is one shared request anyway, so a second refresh would gain nothing.
  Future<AuthSession?>? _refreshInFlight;
  final Stopwatch _sinceTokenSent = clock.stopwatch();

  /// Test-only seam (defaults to [_kAuthNetworkTimeout]) so the boot
  /// discovery/refresh timeout path (#390) can be exercised with a short
  /// duration instead of the real 5s.
  final Duration _authNetworkTimeout;

  LocalPrefs _localPrefs() =>
      _prefs ??= _injectedLocalPrefs ?? createLocalPrefs();

  /// Injected only in tests; production lets `openid_client` create its own
  /// per-request client. Not closed here — a `MockClient` needs none and a
  /// caller-provided real client is the caller's to dispose.
  final http.Client? _http;

  // Imperative read (not watch): discovery is a one-shot cached value, and this
  // is called from event handlers (login/logout/refresh) as well as build(), so
  // `ref.read` is the right pattern — `ref.watch` outside build() is disallowed.
  //
  // A FAILED discovery is not worth caching: without the invalidate, an app
  // opened offline would keep replaying that first error after reconnecting —
  // so no refresh, no sign-in retry and no revocation (#830) until a reload.
  Future<Issuer> _issuer() {
    if (ref.read(oidcIssuerProvider).hasError) {
      ref.invalidate(oidcIssuerProvider);
    }
    return ref.read(oidcIssuerProvider.future);
  }

  Client _client(Issuer issuer, {http.Client? httpClient}) =>
      Client(issuer, AppConfig.oidcClientId, httpClient: httpClient ?? _http);

  Timer? _leavingTimer;

  void _setLeaving(Leaving? leaving) {
    _leavingTimer?.cancel();
    _leavingTimer = leaving == null
        ? null
        : Timer(_kLeavingLimit, () => _setLeaving(null));
    if (ref.mounted) {
      ref.read(leavingForProviderProvider.notifier).state = leaving;
    }
  }

  TokenRevocationQueue? _revocationQueue;

  TokenRevocationQueue _revocations(AuthPlatform platform) =>
      _revocationQueue ??= TokenRevocationQueue(
        platform: platform,
        clientId: AppConfig.oidcClientId,
        issuer: _issuer,
        timeout: _authNetworkTimeout,
        httpClient: _http,
      );

  /// Retries whatever earlier sign-outs still owe the provider (#830), and
  /// keeps [revocationPendingProvider] honest about the outcome.
  Future<void> _flushRevocations(AuthPlatform platform) async {
    // Yield first: [build] starts this, and a provider may not touch another
    // provider's state while it is itself still building.
    await Future<void>.value();
    if (!ref.mounted) return;
    final revocations = _revocations(platform);
    try {
      ref.read(revocationPendingProvider.notifier).state = !revocations.isEmpty;
      await revocations.flush();
      if (!ref.mounted) return;
      ref.read(revocationPendingProvider.notifier).state = !revocations.isEmpty;
    } on UnsupportedError {
      // Non-web target: there is no storage, so nothing can be pending.
    }
  }

  bool _returning = false;

  /// Whether [build] started from a callback with a code. The router reads it
  /// while [build] still runs, so it is set before the first await.
  bool get isReturningFromProvider => _returning;

  Future<void> _reportSignInFailure(Object error) async {
    // [build] may not touch another provider's state while it is still running.
    await Future<void>.value();
    if (ref.mounted) ref.read(loginErrorProvider.notifier).state = error;
  }

  /// Tells the person that the link did not change who is signed in (#1116).
  Future<void> _noteKeptSession() async {
    // [build] may not touch another provider's state while it is still running.
    await Future<void>.value();
    if (ref.mounted) ref.read(linkKeptSessionProvider.notifier).state = true;
  }

  @override
  Future<AuthSession?> build() async {
    _returning = false;
    try {
      final platform = _platform = _injectedPlatform ?? createAuthPlatform();
      final uri = platform.currentUri;
      final otherTabs = platform.storageChanges.listen(
        (_) => _endIfReplaced(platform),
      );
      ref.onDispose(() => unawaited(otherTabs.cancel()));
      // Back from the provider's page with "Back": nothing is leaving any more.
      final shownAgain = platform.pageRestored.listen((_) => _setLeaving(null));
      ref.onDispose(() {
        _leavingTimer?.cancel();
        unawaited(shownAgain.cancel());
      });
      // Finish any sign-out that could not reach the provider: now, and
      // whenever the device comes back online (#830). Never awaited — it must
      // not delay boot.
      final restored =
          (_injectedConnectivityRestored ??
                  createConnectivitySignal().onRestored)
              .listen((_) => unawaited(_flushRevocations(platform)));
      ref.onDispose(() => unawaited(restored.cancel()));
      unawaited(_flushRevocations(platform));
      final code = uri.queryParameters['code'];
      _returning = code != null;
      final startedHere =
          code != null &&
          (platform.readSession(_kVerifier) != null ||
              platform.readSession(_kState) != null);
      if (startedHere) {
        final AuthSession? session;
        try {
          session = await _exchangeCallback(
            platform,
            uri.queryParameters,
          ).timeout(_kExchangeLimit);
        } on TimeoutException {
          // A late answer must not be stored behind the sign-in page.
          _sessionEpoch++;
          // As after a press: the next try must not wait for this discovery.
          if (ref.mounted && ref.read(oidcIssuerProvider).isLoading) {
            ref.invalidate(oidcIssuerProvider);
          }
          rethrow;
        }
        if (session == null) {
          await _reportSignInFailure(StateError('no session from the code'));
        }
        // The current address, not the one read at boot: the router may have
        // added its route since (#912).
        platform.replaceLocation(withoutCallbackParams(platform.currentUri));
        return session;
      }
      // An emailed link opens in another tab or browser, which cannot finish
      // the sign-in that sent it (#1105). Its code is never sent anywhere.
      if (code != null) {
        platform.replaceLocation(withoutCallbackParams(platform.currentUri));
      }
      // Durable storage (localStorage, #390) is the primary source; a
      // one-time migration fallback restores (and rewrites) a refresh token
      // still sitting in the pre-#390 sessionStorage location so an existing
      // session isn't silently dropped by the storage move.
      final refresh = _readLocalWithMigration(platform, _kRefresh);
      if (refresh != null) {
        try {
          final restored = await _refresh(
            platform,
            refresh,
            idToken: _readLocalWithMigration(platform, _kIdToken) ?? '',
            signIn: platform.readLocal(_kSignIn),
            timeout: _authNetworkTimeout,
          );
          if (restored != null) {
            if (code != null) await _noteKeptSession();
            return restored;
          }
        } on Exception catch (e, st) {
          // The token may have been rejected, or signed out in another tab,
          // while boot waited. A stale session would then have no id token, and
          // its store, unproven, would be purged with the unsynced work.
          if (platform.readLocal(_kRefresh) != null) {
            // _refresh() already handles a genuine provider rejection
            // (OpenIdException) internally — wiping the stored tokens and
            // returning null — so anything that reaches here is a network/
            // discovery/timeout failure while restoring the session on boot.
            // The refresh token itself was never rejected: keep the app usable
            // against local PowerSync data (a stale placeholder session,
            // expired by construction so the next accessToken() call retries
            // the refresh) rather than bouncing an offline beekeeper to
            // /login just because they lack signal right now (#390).
            appLog(
              'build(): session restore failed (offline?) — falling back to '
              'a stale local session so the shell stays reachable',
              name: 'auth',
              error: e,
              stackTrace: st,
            );
            if (code != null) await _noteKeptSession();
            return _staleSession(platform, refresh);
          }
        }
      }
      final state = uri.queryParameters['state'] ?? '';
      if (code != null) {
        if (state.startsWith(_kRestartState)) {
          await _reportSignInFailure(StateError('the restart did not sign in'));
        } else {
          await _restartSignIn();
        }
      }
    } catch (e, st) {
      // Deliberately catch-all (not narrowed to Exception): the non-web
      // stub AuthPlatform (widget tests) throws UnsupportedError — an
      // Error, not an Exception — by design (auth_platform_stub.dart), and
      // that must resolve to logged-out here just like a real transient
      // failure would.
      appLog(
        'AuthController.build() failed (non-web target, or a transient '
        'failure) — resolving logged-out',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
      if (_returning) await _reportSignInFailure(e);
    }
    return null;
  }

  /// Starts one ordinary sign-in in place of a callback this tab cannot finish.
  /// The provider's session, which the emailed link made, answers it without a
  /// question; without one, the provider shows its sign-in form.
  Future<void> _restartSignIn() async {
    // [build] may not touch another provider's state while it is still running.
    await Future<void>.value();
    if (!ref.mounted) return;
    _setLeaving(Leaving.restartingSignIn);
    var left = false;
    try {
      left = await _startAuthorize(
        forRegistration: false,
        state: '$_kRestartState${randomVerifier()}',
        discoveryLimit: _authNetworkTimeout,
      );
    } finally {
      if (!left) _setLeaving(null);
    }
  }

  /// A restored-but-unrefreshable session (#390): an expired-by-construction
  /// placeholder carrying the stored refresh token (so `accessToken()`
  /// retries the refresh lazily on the next call) and an **empty**
  /// [AuthSession.accessToken] — `isAuthenticatedProvider` only checks for a
  /// non-null session, so this is enough to unblock the router into the
  /// local-data shell, and `accessToken()` is guarded to hand back `null`
  /// (never this empty string) as the bearer token while it stays
  /// unrefreshed.
  AuthSession _staleSession(AuthPlatform platform, String refreshToken) {
    final idToken = _readLocalWithMigration(platform, _kIdToken) ?? '';
    return AuthSession(
      accessToken: '',
      refreshToken: refreshToken,
      idToken: idToken,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(0),
      signIn: platform.readLocal(_kSignIn),
    );
  }

  /// Reads [key] from durable local storage, falling back to (and migrating
  /// from) the old per-tab sessionStorage location the refresh/id token used
  /// before #390 — so an existing logged-in session isn't silently dropped by
  /// the sessionStorage→localStorage move on the first boot after upgrade.
  String? _readLocalWithMigration(AuthPlatform platform, String key) {
    final local = platform.readLocal(key);
    if (local != null) return local;
    final legacy = platform.readSession(key);
    if (legacy != null) {
      platform.writeLocal(key, legacy);
      platform.removeSession(key);
    }
    return legacy;
  }

  /// Starts login by redirecting the browser to the provider's authorize
  /// endpoint (read from discovery). We generate the PKCE `code_verifier`
  /// ourselves (openid_client's [Flow] keeps it private) and persist it plus the
  /// CSRF `state`, so the callback — a fresh page load — can reconstruct the
  /// same flow and let openid_client validate the state + complete the exchange.
  ///
  /// [idpHint] (#363) names an upstream federation source (e.g.
  /// [kIdpHintGoogle]) to go straight to, sent as the [kIdpHintParam]
  /// parameter on the same standard authorize request. Omit it for the ordinary
  /// "Sign in" action, which lands the user on the provider's own login form.
  /// Everything else — PKCE, `state`, scopes, the redirect URI and the code
  /// exchange in [_exchangeCallback] — is identical either way, which is why a
  /// federated sign-in yields exactly the same token shape from our own issuer
  /// (D-7; docs/architecture/auth.md §8.13).
  Future<void> login({String? idpHint}) => _authorizeUnlessLeaving(
    idpHint == kIdpHintGoogle ? Leaving.googleSignIn : Leaving.signIn,
    idpHint: idpHint,
  );

  /// Starts **account creation** (#647, FR-ONB-1, FR-UX-1) — the login
  /// screen's second, distinct entry point, replacing the instructional copy
  /// that used to tell a new user to press "Sign in" and then hunt for the
  /// provider's small "Sign up." link.
  ///
  /// This is **not** a second, weaker request builder: it runs the very same
  /// [_startAuthorize] as "Sign in" — same discovery, same PKCE verifier and
  /// `state` persistence, same scopes, same `redirect_uri`, same
  /// [_exchangeCallback] on the way back — and only wraps the resulting
  /// authorize request in the provider's account-creation entry point
  /// ([registrationUrlProvider]), which carries it in
  /// [kRegistrationReturnParam] and hands the browser back to it once the
  /// account exists (the `?next` chain auth.md §8.11/§8.13 already proves
  /// end-to-end; the app now puts the user on it directly).
  ///
  /// No [kIdpHintParam] — creating a local account is not a federated
  /// sign-in.
  Future<void> register() => _authorizeUnlessLeaving(Leaving.createAccount);

  Future<void> _authorizeUnlessLeaving(
    Leaving action, {
    String? idpHint,
  }) async {
    if (ref.read(leavingForProviderProvider) != null) return;
    _setLeaving(action);
    var left = false;
    try {
      left = await _startAuthorize(
        forRegistration: action == Leaving.createAccount,
        idpHint: idpHint,
        discoveryLimit: _kSignInDiscoveryLimit,
      );
    } finally {
      if (!left) _setLeaving(null);
    }
  }

  /// The ONE authorize-request builder both entry points share — so "Create
  /// account" can never drift into a weaker request than "Sign in". Returns
  /// whether the browser is now leaving.
  Future<bool> _startAuthorize({
    required bool forRegistration,
    String? idpHint,
    String? state,
    Duration? discoveryLimit,
  }) async {
    // Reset any previous failure at the start of every attempt — tapping
    // "Sign in" again is the retry affordance.
    ref.read(loginErrorProvider.notifier).state = null;
    try {
      final platform = _platform ??= _injectedPlatform ?? createAuthPlatform();
      final discovery = _issuer();
      final issuer = await (discoveryLimit == null
          ? discovery
          : discovery.timeout(discoveryLimit));
      final verifier = randomVerifier();
      final flow = Flow.authorizationCodeWithPKCE(
        _client(issuer),
        codeVerifier: verifier,
        state: state,
        // Federation hint (#363): asks the provider to send the user straight
        // to one upstream identity provider instead of showing its own login
        // form. It is an extra parameter on the STANDARD authorize request —
        // the app still knows nothing but the discovery document, so the
        // provider-agnostic boundary holds (D-7,
        // docs/architecture/oidc-integration.md §1/§7). An unknown or
        // unconfigured hint is ignored by the provider and the user simply
        // gets the normal login page, so this can never dead-end a sign-in.
        additionalParameters: idpHint == null
            ? const {}
            : {kIdpHintParam: idpHint},
        // `offline_access` is required for the provider to issue a refresh
        // token; build() restores a session on (re)load only from a
        // persisted refresh token, so without it a full page reload logs the
        // user out (auth.md §7, #236). The Authentik blueprint already maps
        // offline_access + the refresh_token grant, so requesting it here is
        // all that's needed.
        scopes: const ['openid', 'profile', 'email', 'offline_access'],
      )..redirectUri = Uri.parse(platform.redirectUri);

      platform.writeSession(_kVerifier, verifier);
      platform.writeSession(_kState, flow.state);
      platform.assignLocation(
        forRegistration
            ? _registrationEntryPointFor(flow.authenticationUri)
            : flow.authenticationUri.toString(),
      );
      return true;
    } on Exception catch (e, st) {
      // Most commonly OIDC discovery failing while offline (tapping "Sign
      // in" with no signal) — surface it through state so LoginScreen can
      // show an error/retry affordance instead of this throwing into an
      // unhandled zone error with no user feedback.
      appLog(
        '${forRegistration ? 'register' : 'login'}() failed '
        '(network/discovery failure while offline?)',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
      // A discovery still unanswered would be waited for again by the next try.
      if (e is TimeoutException) ref.invalidate(oidcIssuerProvider);
      ref.read(loginErrorProvider.notifier).state = e;
      return false;
    }
  }

  /// Whether [uri] is the shape `Uri.origin` can answer for — an absolute
  /// http(s) URL with a real host. `.origin` throws a [StateError] on anything
  /// else, and [StateError] is an [Error]: a bug signal, never a value to
  /// catch. Callers test first.
  static bool _isAbsoluteHttpUri(Uri uri) =>
      (uri.isScheme('https') || uri.isScheme('http')) && uri.host.isNotEmpty;

  /// Wraps [authorize] — the standard authorize request — in the provider's
  /// account-creation entry point (#647).
  ///
  /// The return parameter is written as a **same-origin reference**
  /// (`/path?query`) — the form the provider's own executor stores (auth.md
  /// §8.13: `next=<the authorize path, relative>`), and the reason it is not
  /// an open-redirect vector. Nothing user-supplied reaches it either: both
  /// inputs are the discovered authorize endpoint and a compile-time config
  /// value.
  ///
  /// **Every branch below falls back to the plain authorize request** rather
  /// than emitting a wrapper it cannot vouch for. That fall-back is not a
  /// failure state: it is the pre-#647 route, and the provider's own login
  /// page still carries its "Sign up" link (auth.md §8.11). A weaker route to
  /// the same place beats a dead end, and sign-in is unaffected either way.
  /// The three branches:
  ///
  /// 1. **No entry point configured** — this deployment has no self-service
  ///    enrolment. (The login screen already hides the action, so this is
  ///    belt-and-braces.)
  /// 2. **An entry point that is not an absolute http(s) URL on the issuer's
  ///    own origin.** Checked here rather than asserted in a comment: a
  ///    reference resolved against a different origin names a path that origin
  ///    does not serve, so a misconfigured deployment would strand the user
  ///    exactly where #647 set out to stop stranding them.
  ///    `task repo:deploy-urls` pins the two hosts together for the released
  ///    environments; this covers every other build. Shape-testing both URIs
  ///    before reading `.origin` is deliberate — it throws a [StateError] on
  ///    anything else, and an `Error` is not something the caller's
  ///    `on Exception` would turn into the offline retry affordance.
  /// 3. **An authorize path beginning `//`.** Then the reference is
  ///    *protocol-relative*, not same-origin, and does resolve to another
  ///    host — the one case where "relative" would not mean what the rest of
  ///    this doc says. It takes a malformed `authorization_endpoint` in the
  ///    trusted discovery document to reach, so this is defence in depth, not
  ///    a live hole; it is cheap, and it keeps the sentence above true.
  String _registrationEntryPointFor(Uri authorize) {
    final entryPoint = ref.read(registrationUrlProvider);
    if (entryPoint.isEmpty) return authorize.toString();

    void fallBackReason(String why) => appLog(
      '"Create account" falls back to the plain authorize request: $why',
      name: 'auth',
    );

    final target = Uri.parse(entryPoint);
    if (!_isAbsoluteHttpUri(target) || !_isAbsoluteHttpUri(authorize)) {
      fallBackReason(
        'OIDC_REGISTRATION_URL ("$entryPoint") and the discovered authorize '
        'endpoint must both be absolute http(s) URLs',
      );
      return authorize.toString();
    }
    if (target.origin != authorize.origin) {
      fallBackReason(
        'OIDC_REGISTRATION_URL origin (${target.origin}) is not the issuer '
        'origin (${authorize.origin}), so the return reference would not '
        'resolve there',
      );
      return authorize.toString();
    }
    if (authorize.path.startsWith('//')) {
      fallBackReason(
        'the discovered authorize path ("${authorize.path}") would make the '
        'return reference protocol-relative, i.e. point at another host',
      );
      return authorize.toString();
    }

    final next = authorize.hasQuery
        ? '${authorize.path}?${authorize.query}'
        : authorize.path;
    return target
        .replace(
          queryParameters: {
            ...target.queryParameters,
            kRegistrationReturnParam: next,
          },
        )
        .toString();
  }

  /// Logs out via **RP-initiated (front-channel) logout**: clears all local
  /// session state FIRST (so an offline logout still degrades to
  /// locally-logged-out — D-10 doesn't require offline logout to reach the
  /// provider), then redirects the browser to the discovered
  /// `end_session_endpoint` with `id_token_hint` + `post_logout_redirect_uri`
  /// so the provider's SSO session is ended server-side, not just the client's
  /// local token cache (NFR-SEC-1, oidc-integration.md §7).
  ///
  /// Ending that session does not touch the refresh token, so it is revoked
  /// separately (#830): recorded in [TokenRevocationQueue] before the session's
  /// copy is deleted, attempted here before the redirect, and — when the
  /// provider cannot be reached — retried on reconnect and on every later start
  /// until the provider confirms.
  ///
  /// Also **wipes the on-device local store** (#125, FR-TEN-1/FR-TEN-2,
  /// NFR-SEC-1) via [LocalStoreEngine.clear] — not just a
  /// disconnect/dispose — so a second user logging in on the same shared
  /// browser/device never sees the previous session's replicated rows
  /// (SQLite over OPFS/IndexedDB on web) before the next sync reconciles.
  /// This is the offline mirror of the tenancy guarantee (auth.md §6.5): it
  /// holds for the moment **between** sessions, not just within one.
  ///
  /// **Pending-writes-at-purge policy (#125 AC):** logout is a *deliberate*
  /// user action, so any unsynced local writes still queued in PowerSync's
  /// upload queue at this point are **discarded**, not blocked-and-warned —
  /// `clear()` drops the queue along with the replicated rows
  /// (`disconnectAndClear`, powersync_local_store.dart). We accept this
  /// trade-off rather than blocking logout on a flush: the field-first UX
  /// (auth.md, D-10) favors a fast, always-available logout over a screen
  /// that can get stuck offline waiting to sync before it lets the user
  /// leave. There is no separate confirmation prompt for this in v1 — logout
  /// itself is the confirmation. (Membership-loss purges, by contrast, are
  /// not a user action; see `local_data_purge.dart`'s own note on the same
  /// question for that path.)
  ///
  /// From the first step until the browser has left, the app shows only the
  /// "Signing out" screen and no new sign-in can start (#1106,
  /// [leavingForProviderProvider]).
  Future<void> logout() async {
    ref.read(linkKeptSessionProvider.notifier).state = false;
    final session = state.value;
    final platform = _platform;
    // Another person's session may have taken over this browser: the store and
    // the stored tokens are then theirs, and so is the provider's session.
    bool replaced() =>
        session != null &&
        platform != null &&
        _namesAnother(platform.readLocal(_kIdToken), session);
    if (replaced()) {
      _endIfReplaced(platform!);
      return;
    }
    final leaves = session != null && platform != null;
    if (leaves) _setLeaving(Leaving.signingOut);
    var left = false;
    try {
      left = await _signOut(session, platform, replaced);
    } finally {
      // Every way out but a navigation shows the app again.
      if (leaves && !left) _setLeaving(null);
    }
  }

  /// Returns whether the browser is now leaving.
  Future<bool> _signOut(
    AuthSession? session,
    AuthPlatform? platform,
    bool Function() replaced,
  ) async {
    _signingOut = true;
    _sessionEpoch++;

    // Wipe the local store BEFORE clearing session tokens: `clear()` needs
    // no network (pure on-device SQLite teardown) so it is safe to run even
    // fully offline, and doing it first means a crash/interruption between
    // the two steps never leaves stale replicated data behind paired with a
    // session that looks logged out. Best-effort: a wipe failure must not
    // block the user from finishing logout.
    //
    // BOUNDED (#237). "Best-effort" has to mean best-effort against a HANG,
    // not just against a throw: opening/tearing down PowerSync is the one step
    // here that can stall indefinitely, and an unbounded `await` on it parks
    // sign-out forever — the user is left on a screen that still says they are
    // signed in, no end-session request is ever sent, and the SSO session
    // survives. That is what the #237 e2e caught: a confirmed "Sign out" click
    // followed by 60s of ZERO network activity and no navigation. A timeout
    // here degrades to exactly the failure this catch block already accepts.
    try {
      // The store providers depend on this one (#842), so they are reached
      // through the container: `ref` would report a circular dependency.
      final store =
          await (_injectedLocalStore ??
                  () => ref.container.read(localStoreProvider.future))()
              .timeout(_authNetworkTimeout);
      // Asked again: opening the store can take a while.
      if (!replaced()) await store.clear().timeout(_authNetworkTimeout);
    } catch (e, st) {
      // Deliberately catch-all (not narrowed to Exception): a test double's
      // wipe failure (or a real PowerSync failure) can surface as a
      // StateError — an Error, not an Exception — and this must stay
      // best-effort either way: PowerSync was never opened this session, or
      // the wipe failed — local session-token clearing below still logs the
      // user out.
      appLog(
        'logout(): local-store wipe failed (best-effort, continuing)',
        name: 'auth',
        level: LogLevel.error,
        error: e,
        stackTrace: st,
      );
    }
    // What a FIRED bound leaves behind, and why it is safe to continue: no
    // credential survives — `_clearLocalSession()` and `state = AsyncData(null)`
    // below run unconditionally, outside this try. What can survive is
    // replicated org DATA, if `clear()` timed out. The #664/D-38 owner marker
    // is the fail-closed second line for that: `clearPerUserPrefs` always drops
    // `bk.local_store_subject`, so the next sign-in finds no marker in
    // `ensureLocalStoreBelongsTo` and purges before handing the store out.
    // `ref.mounted` guards against the async gap above racing this
    // controller's own disposal (e.g. a test container torn down mid-await;
    // see auth_controller_test.dart) — invalidating a disposed Ref throws.
    // #664/D-38: invalidate the OWNER classification too, and before the
    // provider that reads it. `storeOwnerProvider` is not autoDispose, so a
    // rebuild would otherwise re-run the ownership check against the *stale*
    // KnownOwner cached from the session that is going away — re-stamping
    // `bk.local_store_subject` with a subject whose session just ended, which
    // is exactly the identifier `clearPerUserPrefs` is there to drop.
    if (ref.mounted) ref.container.invalidate(storeOwnerProvider);
    if (ref.mounted) ref.container.invalidate(powerSyncProvider);

    if (replaced()) {
      _signingOut = false;
      _endIfReplaced(platform!);
      return false;
    }

    // Clear local session state — the redirect below may never complete
    // offline, but the user must still end up locally logged out.
    _clearLocalSession(session);
    state = const AsyncData(null);
    _signingOut = false;
    // The bound counts from here: before this, every step has its own.
    if (session != null && platform != null) _setLeaving(Leaving.signingOut);

    if (platform != null) await _flushRevocations(platform);

    if (session == null || platform == null) return false;
    return _leaveToEndSession(platform, session);
  }

  /// Sends the browser to end the provider's session. Returns whether it is
  /// leaving.
  Future<bool> _leaveToEndSession(
    AuthPlatform platform,
    AuthSession session,
  ) async {
    try {
      // Something is still unrevoked, perhaps because the provider is
      // unreachable. Discover afresh to find out: if that fails, stay here —
      // redirecting would replace the app, and with it the notice and the
      // reconnect retry (#830), with the browser's error page. If it succeeds
      // the SSO session can still be ended, so go on.
      if (!_revocations(platform).isEmpty) ref.invalidate(oidcIssuerProvider);

      // Bounded for the same reason as the wipe above: everything between here
      // and `assignLocation` is best-effort, and a stall in any of it means the
      // end-session request is never sent at all (#237).
      final issuer = await _issuer().timeout(_authNetworkTimeout);
      final metadata = issuer.metadata;

      // Front-channel end-session (RP-initiated logout).
      //
      // Both parameters are load-bearing since #237 and they fail differently:
      // the provider now REQUIRES `id_token_hint` (no hint is a 400), and the
      // redirect URI must be an EXACT member of the provider's logout
      // allow-list — so it stays `platform.redirectUri`, the app's own origin,
      // and is never computed from anything a caller supplies.
      final endSession = metadata.endSessionEndpoint;
      if (endSession != null && session.idToken.isNotEmpty) {
        final logoutUrl = endSession.replace(
          queryParameters: {
            'id_token_hint': session.idToken,
            'post_logout_redirect_uri': platform.redirectUri,
          },
        );
        // By way of the provider's cancel step (#958), which only follows a
        // return reference that names no host, hence the path.
        const via = AppConfig.oidcSignOutViaPath;
        // Armed again: the steps above may have used most of the bound.
        _setLeaving(Leaving.signingOut);
        platform.assignLocation(
          (via.isEmpty
                  ? logoutUrl
                  : logoutUrl.replace(
                      path: via,
                      queryParameters: {
                        kSignOutNextParam:
                            '${logoutUrl.path}?${logoutUrl.query}',
                      },
                    ))
              .toString(),
        );
        return true;
      } else {
        // The one path that logs the user out locally while leaving the
        // SERVER-SIDE SSO session alive — the exact guarantee auth.md §7 makes
        // and #237 restored. It is narrow (`_persist` carries the previous id
        // token across a refresh, so a session normally always has one) but it
        // is silent, and silence is what made #237 take as long as it did. Log
        // it so the one case that quietly breaks the guarantee is observable.
        appLog(
          'logout(): no front-channel end-session issued — '
          'endSessionEndpoint=${endSession != null}, '
          'idToken=${session.idToken.isNotEmpty}. The local session is cleared '
          'but the provider SSO session outlives this device (NFR-SEC-1).',
          name: 'auth',
        );
      }
    } on Exception catch (e, st) {
      // Offline / discovery failure: local state is already cleared above, so
      // the user is logged out locally. The provider SSO session/cookie will
      // outlive this device until it expires naturally.
      appLog(
        'logout(): discovery/front-channel end-session failed — already '
        'logged out locally',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
    }
    return false;
  }

  /// Defensive sweep of every local-storage key this controller ever writes —
  /// not just the refresh/id token — so an abandoned mid-flow login (PKCE
  /// verifier/state written but never exchanged) can't leave stale entries.
  /// Also purges the onboarding gate's cached profile/organization snapshot
  /// (#390, `core/storage/local_prefs.dart`) so a second user on the same
  /// shared browser never sees a prior user's cached onboarding state, and
  /// the device-local sync/notification settings (#81) plus the notification
  /// engine's per-event preferences and "already notified" dedup state (#82)
  /// for the same shared-device reason — all are per-installation
  /// preferences, not server-synced, so logout is the only point that can
  /// reset them for the next person to sign in on this device.
  ///
  /// Swallows `UnsupportedError` from the non-web stub [AuthPlatform] (widget
  /// tests run on the VM, where `_platform` is a working object but every
  /// method throws by design — see `auth_platform_stub.dart`) so `logout()`
  /// stays a no-throw local state transition there, matching `build()`'s own
  /// non-web handling.
  void _clearLocalSession(AuthSession? session) {
    final platform = _platform;
    if (platform != null) {
      try {
        // Before the removals below, so a crash in between cannot lose the
        // only thing that can revoke the token (#830). Both copies: another
        // tab may have rotated the stored one since this tab last read it.
        _revocations(platform)
            .add([?session?.refreshToken, ?platform.readLocal(_kRefresh)]);
      } on UnsupportedError {
        // Non-web target: there is no real session storage.
      }
      try {
        platform.removeSession(_kVerifier);
        platform.removeSession(_kState);
        platform.removeLocal(_kRefresh);
        platform.removeLocal(_kIdToken);
        platform.removeLocal(_kSignIn);
      } on UnsupportedError {
        // Non-web target: there is no real session storage to clear.
      }
    }
    // Every per-user key in one list (`kPerUserPrefsKeys`), shared with #664's
    // subject-change purge so the two cannot drift apart — the onboarding
    // snapshots (#390), the device-local sync/notification settings (#81), the
    // notification engine's preferences and dedup state (#82), and the marker
    // naming whose OIDC subject the local store was opened for (#664, D-38).
    // Dropping that last one is safe by construction: a missing marker fails
    // CLOSED in `ensureLocalStoreBelongsTo`, so the next sign-in purges rather
    // than trusts — which also covers the case where the best-effort store
    // wipe above failed.
    clearPerUserPrefs(_localPrefs());
  }

  /// A valid access token, refreshed if within 30s of expiry, or null when
  /// logged out. Used by the PowerSync connector's fetchCredentials.
  Future<String?> accessToken() async {
    final session = state.value;
    final platform = _platform;
    if (session == null || platform == null || _signingOut) return null;
    // Also before discovery, so it works offline.
    if (_endIfReplaced(platform)) return null;
    if (!session.isExpired) return session.accessToken;

    final epoch = _sessionEpoch;
    try {
      final refreshed = await _refresh(
        platform,
        session.refreshToken,
        idToken: session.idToken,
        signIn: session.signIn,
      );
      if (epoch != _sessionEpoch) return null;
      state = AsyncData(refreshed);
      return refreshed?.accessToken;
    } on Exception catch (e, st) {
      // Network/discovery failure while offline (see _refresh's own note):
      // keep the existing, now-expired session rather than logging the user
      // out just because they lack connectivity right now. The (stale)
      // access token is handed back so an offline-tolerant caller (e.g. a
      // request that will itself queue/fail gracefully) can still proceed;
      // the next accessToken() call retries the refresh.
      appLog(
        'accessToken(): refresh failed (offline?) — keeping stale session',
        name: 'auth',
        error: e,
        stackTrace: st,
      );
      // A "stale placeholder" session (offline boot restore, #390 —
      // AuthController._staleSession) carries an empty accessToken: hand
      // back null rather than that empty string, so callers never send a
      // bogus `Authorization: Bearer ` header. A genuinely-expired-but-once-
      // real token is still worth retrying the request with.
      return session.accessToken.isEmpty ? null : session.accessToken;
    }
  }

  /// Ends this tab's session once another tab has signed out, or signed in as
  /// someone else (#982, D-38): the tabs share the local store, so whatever
  /// this one sent from it would go as the wrong user. The store is closed, not
  /// emptied (`powerSyncProvider`), and the stored tokens are the other tab's.
  bool _endIfReplaced(AuthPlatform platform) {
    final session = state.value;
    if (session == null || _signingOut) return false;
    // A session that never had a refresh token has none to miss.
    final signedOut =
        session.refreshToken.isNotEmpty &&
        platform.readLocal(_kRefresh) == null;
    final replaced = _namesAnother(platform.readLocal(_kIdToken), session);
    if (!signedOut && !replaced) return false;
    // Nothing else may remember this tab's token, so revoke it (#889).
    _revocations(platform).add([session.refreshToken]);
    unawaited(_flushRevocations(platform));
    _sessionEpoch++;
    state = const AsyncData(null);
    return true;
  }

  /// Whether [idToken] names somebody other than [session]'s user.
  static bool _namesAnother(String? idToken, AuthSession session) {
    final owner = oidcSubject(idToken);
    return owner != null && owner != oidcSubject(session.idToken);
  }

  /// Whether the id token stored now names somebody other than [subject].
  bool isStoredForAnother(String? subject) {
    final owner = oidcSubject(_platform?.readLocal(_kIdToken));
    return owner != null && owner != subject;
  }

  /// Whether shared storage still holds a session of [subject]: false after a
  /// sign-out, or once another tab signed somebody else in (#1124).
  bool isStoredFor(String? subject) {
    final platform = _platform;
    return platform == null ||
        oidcSubject(platform.readLocal(_kIdToken)) == subject;
  }

  /// Completes the redirect callback: reconstructs the [Flow] with the persisted
  /// verifier + `state`, lets `openid_client` validate the `state` (CSRF) and
  /// perform the PKCE code→token exchange, then persists the resulting session.
  Future<AuthSession?> _exchangeCallback(
    AuthPlatform platform,
    Map<String, String> params,
  ) async {
    final epoch = _sessionEpoch;
    final issuer = await _issuer();
    final verifier = platform.readSession(_kVerifier);
    final expectedState = platform.readSession(_kState);
    final flow = Flow.authorizationCodeWithPKCE(
      _client(issuer),
      state: expectedState,
      codeVerifier: verifier,
      // Must match login()'s requested scopes — including `offline_access` — so
      // the reconstructed flow completes the same exchange and the provider
      // returns a refresh token to persist for session restore (auth.md §7,
      // #236).
      scopes: const ['openid', 'profile', 'email', 'offline_access'],
    )..redirectUri = Uri.parse(platform.redirectUri);

    // Flow.callback throws ArgumentError('State does not match') on a CSRF
    // mismatch; build() swallows it and resolves logged-out.
    final credential = await flow.callback(params);
    final token = await credential.getTokenResponse();
    if (epoch != _sessionEpoch) {
      _revocations(platform).add([?token.refreshToken]);
      unawaited(_flushRevocations(platform));
      return null;
    }

    platform.removeSession(_kVerifier);
    platform.removeSession(_kState);
    // Without an id token nobody can say whose session this is, and a stored
    // one may be another user's (#843, D-38): a failed login.
    final idToken = token['id_token'] as String?;
    if (idToken == null || idToken.isEmpty) {
      appLog('login failed: the response has no id token', name: 'auth');
      _revocations(platform).add([?token.refreshToken]);
      unawaited(_flushRevocations(platform));
      return null;
    }
    // Another tab may be signed in already. Its token is about to be
    // overwritten, so revoke it rather than leave it live and forgotten (#889).
    _revocations(platform).add([?platform.readLocal(_kRefresh)]);
    unawaited(_flushRevocations(platform));
    return _persist(platform, token, newSignIn: randomVerifier());
  }

  /// Refreshes the session, joining a refresh that is already running (#889).
  ///
  /// [timeout], when given, bounds how long the caller waits for discovery + the
  /// token fetch together (only passed by [build]'s boot-time restore path, #390
  /// — see `_kAuthNetworkTimeout`'s own doc comment). `accessToken()` waits
  /// unbounded, possibly for the refresh boot started.
  Future<AuthSession?> _refresh(
    AuthPlatform platform,
    String refreshToken, {
    required String idToken,
    required String? signIn,
    Duration? timeout,
  }) async {
    // One refresh at a time (#889): the provider rotates the token on use, so a
    // second request with the same one is rejected. A token request that seems
    // hung is not shared for ever, or a dead link would block every later try.
    final running = _refreshInFlight;
    final Future<AuthSession?> refresh;
    if (running != null && _sinceTokenSent.elapsed < _kRefreshSharedFor) {
      refresh = running;
    } else {
      _sinceTokenSent
        ..stop()
        ..reset();
      refresh = _refreshInFlight = _redeem(
        platform,
        refreshToken,
        idToken,
        signIn,
      );
      refresh.whenComplete(() {
        if (identical(_refreshInFlight, refresh)) _refreshInFlight = null;
      }).ignore();
    }
    // A timeout only stops the waiting. The request goes on, and a late answer
    // is still stored, so the token it carries is not lost (#889).
    return timeout == null ? refresh : refresh.timeout(timeout);
  }

  /// Redeems [refreshToken], or the newer one another tab has stored for the
  /// same user, and stores the result. One tab at a time does this (#916).
  Future<AuthSession?> _redeem(
    AuthPlatform platform,
    String refreshToken,
    String idToken,
    String? signIn,
  ) async {
    final epoch = _sessionEpoch;
    // Before discovery, so a sign-out in another tab is seen offline too.
    final current = _tokenToRedeem(platform, refreshToken, idToken, signIn);
    if (current == null) return null;
    final issuer = await _issuer();
    return platform.withLock(_kRefreshLock, _kRefreshLockWait, () async {
      if (epoch != _sessionEpoch) return null;
      return _redeemLocked(
        platform,
        issuer,
        current.token,
        idToken,
        current.signIn,
        epoch,
      );
    });
  }

  /// The stored token this tab may redeem in place of [refreshToken], with the
  /// sign-in it belongs to, or null when the tab's session is over.
  ({String token, String? signIn})? _tokenToRedeem(
    AuthPlatform platform,
    String refreshToken,
    String idToken,
    String? signIn,
  ) {
    // Tabs share storage but not memory, so another tab's sign-out shows only
    // there: its token gone, or already awaiting revocation (#830).
    final revocations = _revocations(platform);
    final current = platform.readLocal(_kRefresh);
    if (current == null) return null;
    if (current != refreshToken) {
      // Another tab renewed it, or somebody signed in anew. Only in the second
      // case revoke it: in the first that would end the stored one too.
      final sameUser = _isSameUser(idToken, platform.readLocal(_kIdToken));
      if (!sameUser || platform.readLocal(_kSignIn) != signIn) {
        revocations.add([refreshToken]);
        unawaited(_flushRevocations(platform));
      }
      if (!sameUser) return null;
    }
    if (revocations.contains(current)) return null;
    return (token: current, signIn: platform.readLocal(_kSignIn));
  }

  /// [_redeem] once it holds the lock: storage is read again, because the tab
  /// that held it before may have rotated the token.
  Future<AuthSession?> _redeemLocked(
    AuthPlatform platform,
    Issuer issuer,
    String refreshToken,
    String idToken,
    String? signIn,
    int epoch,
  ) async {
    // The sign-in of [refreshToken]: the first check ran before the lock.
    final current = _tokenToRedeem(platform, refreshToken, idToken, signIn);
    if (current == null) return null;
    refreshToken = current.token;
    signIn = current.signIn;
    final revocations = _revocations(platform);
    try {
      _sinceTokenSent
        ..reset()
        ..start();
      final token =
          await _client(
                issuer,
                httpClient: AbortAfterClient(_kTokenRequestLimit, inner: _http),
              )
              .createCredential(
                refreshToken: refreshToken,
                idToken: platform.readLocal(_kIdToken),
              )
              .getTokenResponse(true);

      final stored = platform.readLocal(_kRefresh);
      if (epoch != _sessionEpoch || stored != refreshToken) {
        // Signed out while this was in flight, here or in another tab, or the
        // stored token was replaced. The one just received is live: revoke it
        // instead of persisting it (#830), unless its sign-in is still in use.
        final inUse =
            epoch == _sessionEpoch &&
            stored != null &&
            _isSameUser(idToken, platform.readLocal(_kIdToken)) &&
            platform.readLocal(_kSignIn) == signIn;
        if (!inUse) {
          revocations.add([?token.refreshToken]);
          unawaited(_flushRevocations(platform));
        }
        if (epoch != _sessionEpoch || stored == null) return null;

        // Replaced by the SAME user: another tab's overlapping refresh also
        // succeeded. Nobody signed out, so carry on with the stored refresh
        // token. A different user, or one that cannot be read, never gets this
        // session.
        final storedIdToken = platform.readLocal(_kIdToken) ?? '';
        final access = token.accessToken;
        if (access == null ||
            !_isSameUser(token['id_token'] as String?, storedIdToken)) {
          return null;
        }
        return AuthSession(
          accessToken: access,
          refreshToken: stored,
          idToken: storedIdToken,
          expiresAt: _expiryOf(token),
          signIn: platform.readLocal(_kSignIn),
        );
      }
      // A renewal may omit either token; the stored ones then still hold.
      return _persist(
        platform,
        token,
        keptRefresh: refreshToken,
        keptIdToken: platform.readLocal(_kIdToken),
      );
    } on OpenIdException {
      // A genuine rejection (invalid_grant/expired) from the provider.
      if (epoch != _sessionEpoch) return null;
      final stored = platform.readLocal(_kRefresh);
      if (stored == refreshToken) {
        // The stored token itself is no longer good, so it's safe (and correct)
        // to drop the persisted session and resolve to logged-out rather than
        // looping.
        platform.removeLocal(_kRefresh);
        platform.removeLocal(_kIdToken);
        platform.removeLocal(_kSignIn);
        return null;
      }
      // Another tab got there first and stored a newer one: that one was not
      // rejected, so keep it (#889) and use it if it is this user's.
      return _redeemLocked(
        platform,
        issuer,
        refreshToken,
        idToken,
        signIn,
        epoch,
      );
    }
    // Any other failure (network/discovery timeout, DNS failure, etc. while
    // offline) intentionally propagates rather than being swallowed here: the
    // refresh token was never actually rejected, so wiping it would strand an
    // offline beekeeper — they'd have to log in again even once signal
    // returns. Callers (accessToken()/build()) decide how to degrade.
  }

  /// Whether both id tokens name the same user. False when either is unreadable.
  static bool _isSameUser(String? a, String? b) {
    final subject = oidcSubject(a);
    return subject != null && subject == oidcSubject(b);
  }

  /// Only a renewal passes [keptRefresh] and [keptIdToken] (#843): a login
  /// must never inherit what an earlier user left in storage. Only a login
  /// passes [newSignIn].
  AuthSession? _persist(
    AuthPlatform platform,
    TokenResponse token, {
    String? keptRefresh,
    String? keptIdToken,
    String? newSignIn,
  }) {
    final access = token.accessToken;
    if (access == null) return null;
    final refresh = token.refreshToken ?? '';
    final effectiveRefresh = refresh.isNotEmpty ? refresh : keptRefresh ?? '';
    // Read `id_token` off the raw response (not the typed `.idToken` getter,
    // which throws when absent): a refresh often omits it.
    final rawIdToken = token['id_token'] as String?;
    final idToken = (rawIdToken != null && rawIdToken.isNotEmpty)
        ? rawIdToken
        : keptIdToken ?? '';

    // Durable storage (localStorage, #390) so the session survives a
    // browser restart — see AuthPlatform.readLocal/writeLocal's own doc.
    // The id token first: other tabs compare users on every write (#982), and
    // must never see the new refresh token under the old user or sign-in.
    if (newSignIn != null) platform.writeLocal(_kSignIn, newSignIn);
    if (idToken.isNotEmpty) platform.writeLocal(_kIdToken, idToken);
    if (effectiveRefresh.isNotEmpty) {
      platform.writeLocal(_kRefresh, effectiveRefresh);
    } else {
      platform.removeLocal(_kRefresh);
    }
    return AuthSession(
      accessToken: access,
      refreshToken: effectiveRefresh,
      idToken: idToken,
      expiresAt: _expiryOf(token),
      signIn: platform.readLocal(_kSignIn),
    );
  }

  static DateTime _expiryOf(TokenResponse token) =>
      token.expiresAt ??
      DateTime.now().add(token.expiresIn ?? const Duration(minutes: 5));
}
