/// Whole days from the calendar day of [from] to that of [to], negative when
/// [to] is earlier. The time of day is ignored.
///
/// Counted on **UTC** midnights. Subtracting local midnights loses an hour
/// across a spring-forward DST transition, and [Duration.inDays] truncates
/// that 23-hour day off the count, so a 3-day gap reads as 2 (#665). The UTC
/// instants are never stored or displayed.
int daysBetweenCalendarDays(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
