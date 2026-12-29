import 'dart:async';

import 'package:beekeepingit_client/core/api/api_client.dart';
import 'package:beekeepingit_client/core/auth/auth_controller.dart';
import 'package:beekeepingit_client/features/organization/organization_repository.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// `confirm()` asks for the organization again after the server refused a
/// change as made for another one (#1124).
class _Repository implements OrganizationRepository {
  late Future<Organization> Function() answer;
  int requests = 0;

  @override
  Future<Organization> fetchMine() {
    requests++;
    return answer();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Clock implements Stopwatch {
  @override
  Duration elapsed = Duration.zero;

  @override
  bool isRunning = false;

  @override
  void start() => isRunning = true;

  @override
  void reset() => elapsed = Duration.zero;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controller extends OrganizationController {
  @override
  Future<Organization?> build() async => _organization('org-a');
}

class _SignedIn extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool value) => state = value;
}

final _signedIn = NotifierProvider<_SignedIn, bool>(_SignedIn.new);

/// A request of the first person is out while another one signs in; [ask] sends
/// it and [late] answers it. Returns what the second person sees.
Future<AsyncValue<Organization?>> _answeredAfterAChangeOfPerson(
  Future<void> Function(OrganizationController) ask,
  void Function(Completer<Organization>) late,
) async {
  var next = () async => _organization('org-first');
  final repository = _Repository()..answer = (() => next());
  final container = ProviderContainer(
    overrides: [
      isAuthenticatedProvider.overrideWith((ref) => ref.watch(_signedIn)),
      organizationRepositoryProvider.overrideWithValue(repository),
    ],
  );
  addTearDown(container.dispose);
  container.listen(organizationProvider, (_, _) {});
  await container.read(organizationProvider.future);

  final pending = Completer<Organization>();
  next = () => pending.future;
  final asked = ask(container.read(organizationProvider.notifier));

  container.read(_signedIn.notifier).set(false);
  await pumpEventQueue();
  next = () async => _organization('org-second');
  container.read(_signedIn.notifier).set(true);
  await pumpEventQueue();
  expect(container.read(organizationProvider).value?.id, 'org-second');

  late(pending);
  await asked;
  await pumpEventQueue();
  return container.read(organizationProvider);
}

Organization _organization(String id, {bool fromCache = false}) => Organization(
  id: id,
  name: id,
  address: '',
  createdBy: 'u1',
  role: 'user',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
  fromCache: fromCache,
);

void main() {
  late _Repository repository;
  late _Clock clock;
  late ProviderContainer container;

  setUp(() async {
    repository = _Repository()..answer = () async => _organization('org-b');
    clock = _Clock();
    container = ProviderContainer(
      overrides: [
        organizationProvider.overrideWith(_Controller.new),
        organizationRepositoryProvider.overrideWithValue(repository),
        organizationConfirmClockProvider.overrideWithValue(clock),
      ],
    );
    addTearDown(container.dispose);
    await container.read(organizationProvider.future);
  });

  Future<void> confirm() =>
      container.read(organizationProvider.notifier).confirm();

  String? current() => container.read(organizationProvider).value?.id;

  test('takes the answer of the server', () async {
    await confirm();

    expect(current(), 'org-b');
  });

  test('takes "no organization" from the server', () async {
    repository.answer = () async => throw const ApiException(
      statusCode: 404,
      code: 'resource.not_found',
      detail: 'Not found',
    );

    await confirm();

    expect(container.read(organizationProvider).value, isNull);
    expect(container.read(organizationProvider).hasError, isFalse);
  });

  for (final (what, answer) in <(String, Future<Organization> Function())>[
    ('a failure', () async => throw Exception('offline')),
    (
      'a cached answer',
      () async => _organization('org-cached', fromCache: true),
    ),
  ]) {
    test('keeps the organization on $what', () async {
      repository.answer = answer;

      await confirm();

      expect(current(), 'org-a');
      expect(container.read(organizationProvider).hasError, isFalse);
    });
  }

  for (final (what, ask)
      in <(String, Future<void> Function(OrganizationController))>[
        ('confirm', (c) => c.confirm()),
        ('refresh', (c) => c.refresh()),
      ]) {
    for (final (answer, late)
        in <(String, void Function(Completer<Organization>))>[
          (
            '"no organization"',
            (c) => c.completeError(
              const ApiException(
                statusCode: 404,
                code: 'resource.not_found',
                detail: 'Not found',
              ),
            ),
          ),
          ('organization', (c) => c.complete(_organization('org-first'))),
        ]) {
      test('a late $answer of $what is not given to the next person', () async {
        final seen = await _answeredAfterAChangeOfPerson(ask, late);

        expect(seen.value?.id, 'org-second');
      });
    }
  }

  test('asks at most once a minute', () async {
    await confirm();
    clock.elapsed = const Duration(seconds: 59);
    await confirm();
    expect(repository.requests, 1);

    clock.elapsed = const Duration(seconds: 60);
    await confirm();
    expect(repository.requests, 2);
  });
}
