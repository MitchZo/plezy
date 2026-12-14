/// When scheduled blocks (time slots and marathons) start, worked out from
/// their recurrence on the device's clock, and how to describe it.
library;

import 'package:intl/intl.dart';

import '../i18n/app_locale_utils.dart';
import '../i18n/strings.g.dart';
import '../utils/formatters.dart';
import 'virtual_channel.dart';

/// The name of [weekday] ([DateTime.monday] … [DateTime.sunday]) in the
/// app's language: short ("Sat") or, with [long], full ("Saturday").
String weekdayName(int weekday, {bool long = false}) {
  // 2024-01-01 was a Monday.
  final day = DateTime(2024, 1, weekday);
  final locale = LocaleSettings.currentLocale.intlLocaleName;
  return (long ? DateFormat.EEEE(locale) : DateFormat.E(locale)).format(day);
}

/// The next [count] times [recurrence] starts at or after [from], in local
/// time. A one-off block that has already started gives none.
List<DateTime> upcomingStarts(Recurrence recurrence, DateTime from, {int count = 3}) {
  final now = from.toLocal();
  // Day arithmetic in the constructor keeps the start on the wall clock
  // across a daylight-saving change.
  DateTime startOn(DateTime day) => DateTime(day.year, day.month, day.day, 0, recurrence.startMinute);

  final date = recurrence.date;
  if (date != null) {
    final start = startOn(date);
    return start.isBefore(now) ? const [] : [start];
  }
  if (recurrence.weekdays.isEmpty || count <= 0) return const [];
  final result = <DateTime>[];
  for (var i = 0; result.length < count && i <= 7 * count + 7; i++) {
    final day = DateTime(now.year, now.month, now.day + i);
    if (!recurrence.weekdays.contains(day.weekday)) continue;
    final start = startOn(day);
    if (!start.isBefore(now)) result.add(start);
  }
  return result;
}

/// [weekdays] as people say them: "Every day", "Weekdays", "Weekends", or
/// the days in week order ("Mon, Wed, Fri").
String weekdaysLabel(Iterable<int> weekdays) {
  final days = weekdays.toSet();
  final vc = t.virtualChannels;
  if (days.isEmpty) return vc.noDays;
  if (days.length == 7) return vc.everyDay;
  if (days.length == 5 && !days.contains(DateTime.saturday) && !days.contains(DateTime.sunday)) return vc.weekdays;
  if (days.length == 2 && days.contains(DateTime.saturday) && days.contains(DateTime.sunday)) return vc.weekends;
  return [
    for (var d = DateTime.monday; d <= DateTime.sunday; d++)
      if (days.contains(d)) weekdayName(d),
  ].join(', ');
}

/// [minuteOfDay] (0–1439) as a clock time.
String startTimeLabel(int minuteOfDay, {required bool is24Hour}) =>
    formatClockTime(DateTime(2000, 1, 1, 0, minuteOfDay), is24Hour: is24Hour);

/// When a block airs, for its row: "Sat · 6:00 AM" or "Dec 19, 2026 · 2:00 PM".
String recurrenceLabel(Recurrence recurrence, {required bool is24Hour}) {
  final time = startTimeLabel(recurrence.startMinute, is24Hour: is24Hour);
  final date = recurrence.date;
  if (date != null) return '${DateFormat.yMMMd(LocaleSettings.currentLocale.intlLocaleName).format(date)} · $time';
  return '${weekdaysLabel(recurrence.weekdays)} · $time';
}

/// A length in minutes as "45 min", "2 h" or "1 h 30 min".
String durationLabel(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  final vc = t.virtualChannels;
  if (h == 0) return vc.durationMinutes(m: m);
  return m == 0 ? vc.durationHours(h: h) : vc.durationHoursMinutes(h: h, m: m);
}
