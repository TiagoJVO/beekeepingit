import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';

import '../../features/organization/organization_repository.dart';
import 'powersync_service.dart';

/// "Try again" for a failed load (#1077). Invalidating a derived provider does
/// not re-run the failed one it watches, so this re-runs, of [failed] and the
/// two everything depends on, those that hold an error. Only those: a working
/// [powerSyncProvider] must never be closed and reopened.
void retryLoad(WidgetRef ref, List<ProviderBase<AsyncValue<Object?>>> failed) {
  for (final provider in <ProviderBase<AsyncValue<Object?>>>[
    powerSyncProvider,
    organizationProvider,
    ...failed,
  ]) {
    // The replacement the deprecation names does not exist in riverpod 3.5.0.
    // ignore: deprecated_member_use
    if (ref.exists(provider) && ref.read(provider).hasError) {
      ref.invalidate(provider);
    }
  }
}

/// The retry of a local read: three short tries, so that a failure shows in
/// seconds rather than after Riverpod's minute of back-off. Only for a read
/// whose failure a LoadErrorView covers; the others keep the default.
Duration? localReadRetry(int retryCount, Object error) =>
    error is Error || error is ProviderException || retryCount >= 3
    ? null
    : Duration(milliseconds: 200 << retryCount);

/// For a repository provider: a form only `ref.read`s it, so a scheduled retry
/// would never run and its `.future` would stay pending. [powerSyncProvider]
/// and the streams above retry themselves.
Duration? noRetry(int retryCount, Object error) => null;
