import 'package:beekeepingit_client/core/sync/data_version_lock.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_data_locks.dart';

const _retry = Duration(milliseconds: 5);

Future<void> _aFewRetries() => Future<void>.delayed(_retry * 10);

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 3000 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue, reason: 'timed out waiting');
}

void main() {
  late FakeOrigin origin;

  setUp(() => origin = FakeOrigin());

  (FakeTab, DataVersionGate) tab(String version) {
    final tab = FakeTab(origin);
    final gate = DataVersionGate(tab, version: version, retryEvery: _retry);
    addTearDown(gate.dispose);
    return (tab, gate);
  }

  test(
    'another version has the data: waits, then reloads once it is gone',
    () async {
      final (old, oldGate) = tab('1');
      final (next, gate) = tab('2');
      expect(await oldGate.enter(), isTrue);

      expect(await gate.enter(), isFalse);
      expect(gate.waiting.value, isTrue);
      await _aFewRetries();
      expect(next.reloads, 0);

      old.close();
      await _until(() => next.reloads == 1);
    },
  );

  test('the same version does not wait', () async {
    expect(await tab('1').$2.enter(), isTrue);
    final (_, second) = tab('1');
    expect(await second.enter(), isTrue);
    expect(second.waiting.value, isFalse);
  });

  test('two versions starting together: one opens', () async {
    final (_, first) = tab('1');
    final (_, second) = tab('2');
    expect(await Future.wait([first.enter(), second.enter()]), [true, false]);
  });

  test('asked twice, a page takes one lock', () async {
    final (_, gate) = tab('1');
    await Future.wait([gate.enter(), gate.enter()]);
    expect(origin.held, hasLength(1));
  });

  test(
    'a waiting tab does not block a third tab of the running version',
    () async {
      await tab('1').$2.enter();
      await tab('2').$2.enter();
      expect(await tab('1').$2.enter(), isTrue);
    },
  );

  test('two waiting tabs both show the message', () async {
    await tab('1').$2.enter();
    final (_, second) = tab('2');
    final (_, third) = tab('3');
    expect(await Future.wait([second.enter(), third.enter()]), [false, false]);
    expect(second.waiting.value, isTrue);
    expect(third.waiting.value, isTrue);
  });

  test('no lock support: opens as today', () async {
    final gate = DataVersionGate(null, version: '2');
    expect(await gate.enter(), isTrue);
    expect(gate.waiting.value, isFalse);
  });

  test('an error from the locks: opens as today', () async {
    await tab('1').$2.enter();
    final (broken, gate) = tab('2');
    broken.failing = true;
    expect(await gate.enter(), isTrue);
    expect(gate.waiting.value, isFalse);
  });
}
