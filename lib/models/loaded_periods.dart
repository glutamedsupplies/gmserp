import 'time_card_table.dart';
import 'time_entry.dart';

typedef DateRange = ({DateTime start, DateTime end});

/// Payroll cut-off containing [date]: the 1st–15th or the 16th–end of month.
TimeCardPeriodFilter cutoffFilterFor(DateTime date) => date.day <= 15
    ? TimeCardPeriodFilter.last15Days
    : TimeCardPeriodFilter.days16ToEnd;

DateRange cutoffBounds(DateTime date) =>
    periodBounds(cutoffFilterFor(date), date);

/// What screens download without being asked: the current cut-off, widened
/// to the start of this week so weekly totals stay correct, up to today.
DateRange defaultLoadRange(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final weekStart = today.subtract(Duration(days: today.weekday - 1));
  final cutoffStart = cutoffBounds(today).start;
  return (
    start: weekStart.isBefore(cutoffStart) ? weekStart : cutoffStart,
    end: today,
  );
}

/// Start of the cut-off before the one starting at [cutoffStart].
DateTime previousCutoffStart(DateTime cutoffStart) => cutoffStart.day > 15
    ? DateTime(cutoffStart.year, cutoffStart.month, 1)
    : DateTime(cutoffStart.year, cutoffStart.month - 1, 16);

/// Oldest `createdAt` that notification and announcement feeds download:
/// the start of the previous cut-off, so nothing vanishes on the 1st or 16th.
DateTime recentFeedStart(DateTime now) =>
    previousCutoffStart(cutoffBounds(now).start);

/// Days of history the Activity page and its badge download at a time.
const activityWindowDays = 7;

/// Oldest `createdAt` the Activity page downloads first: one week back.
DateTime activityFeedStart(DateTime now) =>
    DateTime(now.year, now.month, now.day - activityWindowDays);

/// Start of the week of activity before the one starting at [since].
DateTime previousActivityStart(DateTime since) =>
    DateTime(since.year, since.month, since.day - activityWindowDays);

/// Date ranges already downloaded for one owner (a user or a company), so
/// older periods are fetched only when the user asks for them.
class LoadedPeriods {
  final List<({String start, String end})> _ranges = [];
  String? _owner;

  List<({String start, String end})> get ranges => List.unmodifiable(_ranges);

  /// Forgets every range when [owner] differs from the last one.
  void useOwner(String owner) {
    if (_owner == owner) return;
    _owner = owner;
    _ranges.clear();
  }

  void clear() {
    _owner = null;
    _ranges.clear();
  }

  void add(DateTime start, DateTime end) {
    final range = (start: formatWorkDate(start), end: formatWorkDate(end));
    if (!_ranges.contains(range)) _ranges.add(range);
  }

  bool _coversDay(String day) =>
      _ranges.any((r) => r.start.compareTo(day) <= 0 && r.end.compareTo(day) >= 0);

  /// Whether every day from [start] to [end] that can hold records (up to
  /// [now]) has been downloaded.
  bool covers(DateTime start, DateTime end, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    final today = DateTime(clock.year, clock.month, clock.day);
    final last = end.isAfter(today) ? today : end;
    for (
      var day = DateTime(start.year, start.month, start.day);
      !day.isAfter(last);
      day = DateTime(day.year, day.month, day.day + 1)
    ) {
      if (!_coversDay(formatWorkDate(day))) return false;
    }
    return true;
  }
}
