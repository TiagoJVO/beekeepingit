// Server errors are worded from their code, in both languages (#1077, #985).

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/l10n/error_messages.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations_en.dart';
import 'package:beekeepingit_client/l10n/gen/app_localizations_pt.dart';
import 'package:flutter_test/flutter_test.dart';

const _raw = 'raw server text';

ApiException _error(String code, [int status = 400]) =>
    ApiException(statusCode: status, code: code, detail: _raw);

void main() {
  for (final l10n in [AppLocalizationsEnGb(), AppLocalizationsPtPt()]) {
    group(l10n.localeName, () {
      final cases = <Object, String>{
        const ApiNetworkException(_raw): l10n.errorNetwork,
        _error('auth.unauthorized', 401): l10n.errorUnauthorized,
        _error('auth.forbidden', 403): l10n.errorForbidden,
        _error('resource.not_found', 404): l10n.errorNotFound,
        _error('resource.conflict', 409): l10n.errorConflict,
        _error('rate.limited', 429): l10n.errorRateLimited,
        _error('validation.failed', 422): l10n.errorValidation,
        _error('internal.error', 500): l10n.errorServer,
        _error('organizations.identity_unavailable', 503): l10n.errorServer,
        _error('something.new', 502): l10n.errorServer,
        _error('something.new'): l10n.errorGeneric,
      };

      test('every code has its words, never the server text', () {
        for (final MapEntry(key: error, value: words) in cases.entries) {
          final message = serverErrorMessage(l10n, error);
          expect(message, words, reason: '$error');
          expect(message, isNot(contains(_raw)));
        }
      });

      test('anything else has no server reason', () {
        expect(serverErrorMessage(l10n, StateError(_raw)), isNull);
        expect(serverErrorMessage(l10n, Exception(_raw)), isNull);
      });

      test('field errors are worded from their code', () {
        String field(String code) => serverFieldErrorMessage(
          l10n,
          ApiFieldError(field: 'name', code: code, message: _raw),
        );
        expect(field('required'), l10n.fieldErrorRequired);
        expect(field('too_long'), l10n.fieldErrorTooLong);
        expect(field('something_new'), l10n.fieldErrorInvalid);
      });

      test('an action says why, or to try again', () {
        const failed = 'Failed.';
        expect(
          actionErrorMessage(l10n, failed, _error('rate.limited', 429)),
          '$failed ${l10n.errorRateLimited}',
        );
        for (final error in [StateError(_raw), _error('something.new')]) {
          expect(
            actionErrorMessage(l10n, failed, error),
            '$failed ${l10n.errorTryAgain}',
          );
        }
      });
    });
  }
}
