import 'package:beekeepingit_client/core/api/api_client.dart';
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
