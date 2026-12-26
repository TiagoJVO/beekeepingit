import 'package:beekeepingit_client/core/auth/auth_platform.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the address bar is left with after a sign-in (#912, FR-ONB-1).
void main() {
  String cleaned(String address) =>
      withoutCallbackParams(Uri.parse(address)).toString();

  test('the callback parameters go, with no bare `?` left', () {
    expect(
      cleaned('https://app.example/?code=c&state=s&session_state=x&iss=i'),
      'https://app.example/',
    );
  });

  test('the route after `#` is kept', () {
    expect(
      cleaned('https://app.example/?code=c&state=s#/login'),
      'https://app.example/#/login',
    );
  });

  test('other parameters, the path and the port are kept', () {
    expect(
      cleaned('https://app.example:8443/a?lang=pt&code=c&lang=en'),
      'https://app.example:8443/a?lang=pt&lang=en',
    );
  });
}
