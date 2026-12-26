import 'package:beekeepingit_client/core/calendar_days.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the same day is zero days apart', () {
    expect(
      daysBetweenCalendarDays(DateTime(2026, 5, 4), DateTime(2026, 5, 4)),
      0,
    );
  });

  test('a later start gives a negative number', () {
    expect(
      daysBetweenCalendarDays(DateTime(2026, 5, 4), DateTime(2026, 5, 1)),
      -3,
    );
  });

  test('the time of day is ignored', () {
    expect(
      daysBetweenCalendarDays(
        DateTime(2026, 5, 4, 23, 59),
        DateTime(2026, 5, 5, 0, 1),
      ),
      1,
    );
  });

  // Only meaningful in a zone with DST, such as the TZ=Europe/Lisbon CI sets.
  test('counts whole days across both DST transitions', () {
    expect(
      daysBetweenCalendarDays(DateTime(2026, 3, 28), DateTime(2026, 3, 30)),
      2,
    );
    expect(
      daysBetweenCalendarDays(DateTime(2026, 10, 24), DateTime(2026, 10, 26)),
      2,
    );
  });
}
