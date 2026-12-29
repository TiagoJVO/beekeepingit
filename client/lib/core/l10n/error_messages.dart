/// Plain, translated words for a failed request (FR-UX-1, NFR-I18N-1, #1077).
/// Never the server's `detail` or `message`, which are English and technical.
library;

import '../../l10n/gen/app_localizations.dart';
import '../api/api_client.dart';

/// Why the server request failed, or null when [error] is not from one.
String? serverErrorMessage(AppLocalizations l10n, Object error) =>
    switch (error) {
      ApiNetworkException() => l10n.errorNetwork,
      ApiException(code: 'auth.unauthorized') => l10n.errorUnauthorized,
      ApiException(code: 'auth.forbidden') => l10n.errorForbidden,
      ApiException(code: 'resource.not_found') => l10n.errorNotFound,
      ApiException(code: 'resource.conflict') => l10n.errorConflict,
      ApiException(code: 'rate.limited') => l10n.errorRateLimited,
      ApiException(code: 'validation.failed') => l10n.errorValidation,
      final ApiException e when _isServerFault(e) => l10n.errorServer,
      ApiException() => l10n.errorGeneric,
      _ => null,
    };

bool _isServerFault(ApiException e) =>
    e.statusCode >= 500 ||
    e.code == 'internal.error' ||
    e.code.endsWith('.identity_unavailable');

/// What is wrong with one field the server rejected.
String serverFieldErrorMessage(AppLocalizations l10n, ApiFieldError error) =>
    switch (error.code) {
      'required' => l10n.fieldErrorRequired,
      'too_long' => l10n.fieldErrorTooLong,
      _ => l10n.fieldErrorInvalid,
    };

/// The toast for a failed server action: [failed] ("Could not ...") and then
/// the reason, or "Try again." when there is none to give.
String actionErrorMessage(AppLocalizations l10n, String failed, Object error) {
  final reason = serverErrorMessage(l10n, error);
  if (reason == null || reason == l10n.errorGeneric) {
    return '$failed ${l10n.errorTryAgain}';
  }
  return '$failed $reason';
}
