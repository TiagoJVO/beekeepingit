import 'auth_platform_stub.dart'
    if (dart.library.js_interop) 'auth_platform_web.dart';

/// Browser-side capabilities the OIDC redirect flow needs, abstracted so the
/// web implementation (package:web) stays out of VM-run widget tests. On the
/// VM a stub is used (auth is never exercised there).
abstract interface class AuthPlatform {
  /// The redirect URI registered with the identity provider — the app's own
  /// origin unless overridden by `--dart-define=OIDC_REDIRECT_URI`.
  String get redirectUri;

  /// Current page URL (to read the `?code=`/`?state=` callback params).
  Uri get currentUri;

  /// Navigate the browser to [url] (the provider's authorize/end-session URL).
  void assignLocation(String url);

  /// Replace the current URL without reloading (to strip callback params).
  void replaceLocation(Uri uri);

  String? readSession(String key);
  void writeSession(String key, String value);
  void removeSession(String key);

  /// Durable (survives browser restart) storage — `localStorage` on web
  /// (#390). Used for the refresh + id token so a closed/reopened browser
  /// still has a session to restore, unlike [readSession]/[writeSession]'s
  /// per-tab `sessionStorage`, which the PKCE `code_verifier`/`state` stay on
  /// (intentionally ephemeral, single-flow — see auth_controller.dart).
  String? readLocal(String key);
  void writeLocal(String key, String value);
  void removeLocal(String key);

  /// An event each time another tab of this origin changes its storage.
  Stream<void> get storageChanges;

  /// An event each time the browser shows this page again from its back-forward
  /// cache, with its memory as it was when it left.
  Stream<void> get pageRestored;

  /// Runs [body] while no other tab of this origin runs one under [name] (Web
  /// Locks). Throws [TimeoutException], and never runs [body], when the lock is
  /// not free within [wait]. A browser without the API just runs [body].
  Future<T> withLock<T>(String name, Duration wait, Future<T> Function() body);
}

/// What the provider adds to the address when it sends the browser back.
const _callbackParams = {'code', 'state', 'session_state', 'iss'};

/// [address] without the sign-in callback's parameters, and nothing else
/// changed: the router's `#` route stays, and no bare `?` is left (#912).
Uri withoutCallbackParams(Uri address) {
  final kept = {
    for (final MapEntry(:key, :value) in address.queryParametersAll.entries)
      if (!_callbackParams.contains(key)) key: value,
  };
  return Uri(
    scheme: address.scheme,
    host: address.host,
    port: address.hasPort ? address.port : null,
    path: address.path,
    queryParameters: kept.isEmpty ? null : kept,
    fragment: address.hasFragment ? address.fragment : null,
  );
}

/// Constructs the platform implementation for the current target.
AuthPlatform createAuthPlatform() => makeAuthPlatform();
