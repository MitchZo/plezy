/// Where a channel's special programming sits in the week, and where two
/// blocks overlap. Blocks never cut each other off: one that comes due while
/// another airs waits for it to end, so an overlap makes the later block air
/// late or shorter. The week schedule shows these, with a fix.
library;

import 'virtual_channel.dart';

const _day = 24 * 60;
const _week = 7 * _day;

/// One airing of [block] on the week grid: on [weekday] (1 Monday to 7
/// Sunday) from [startMinute] for [minutes], which may run past midnight.
/// [date] is set for a one-time block.
class BlockAiring {
  const BlockAiring({
    required this.block,
    required this.weekday,
    required this.startMinute,
    required this.minutes,
    this.date,
  });

  final ChannelBlock block;
  final int weekday;
  final int startMinute;
  final int minutes;
  final DateTime? date;

  int get endMinute => startMinute + minutes;

  /// Whether it runs past midnight into the next day.
  bool get pastMidnight => endMinute > _day;
}

/// Every airing of [blocks] in a week. [lengthOf] gives a block's length:
/// a time slot's window, a marathon's movies added up; null while unknown
/// (a marathon still being counted), when it shows an hour long and is not
/// checked for overlaps.
List<BlockAiring> blockAirings(List<ChannelBlock> blocks, Duration? Function(ChannelBlock block) lengthOf) => [
  for (final block in blocks)
    for (final weekday in _weekdaysOf(block.recurrence))
      BlockAiring(
        block: block,
        weekday: weekday,
        startMinute: block.recurrence.startMinute,
        minutes: lengthOf(block)?.inMinutes ?? 60,
        date: block.recurrence.date,
      ),
];

Iterable<int> _weekdaysOf(Recurrence recurrence) {
  final date = recurrence.date;
  if (date != null) return [date.weekday];
  return {...recurrence.weekdays}.where((d) => d >= DateTime.monday && d <= DateTime.sunday).toList()..sort();
}

/// Two blocks that overlap: [later] comes due while [first] is still on, on
/// [weekdays] (or on [date], for a one-time block) from [fromMinute] to
/// [toMinute] of that day. [fixStartMinute] is when [later] could start
/// instead, right after [first] ends (rounded up to the quarter hour); null
/// when that would be past midnight.
class BlockOverlap {
  const BlockOverlap({
    required this.first,
    required this.later,
    required this.weekdays,
    required this.fromMinute,
    required this.toMinute,
    required this.firstEndMinute,
    this.date,
  });

  final ChannelBlock first;
  final ChannelBlock later;
  final List<int> weekdays;
  final DateTime? date;
  final int fromMinute;
  final int toMinute;

  /// When [first] ends, in minutes from the start of the overlap's day.
  final int firstEndMinute;

  int? get fixStartMinute {
    final rounded = (firstEndMinute + 14) ~/ 15 * 15;
    return rounded < _day ? rounded : null;
  }
}

/// The overlaps among [airings], one per pair of blocks and time of day,
/// with the days it happens on. Blocks of unknown length are left out by
/// the caller passing only known ones; a block never overlaps itself.
List<BlockOverlap> findOverlaps(List<BlockAiring> airings) {
  final found = <String, ({BlockAiring first, BlockAiring later, int from, int to, int firstEnd, Set<int> days})>{};
  for (var i = 0; i < airings.length; i++) {
    for (var j = i + 1; j < airings.length; j++) {
      final a = airings[i];
      final b = airings[j];
      if (identical(a.block, b.block) || a.block.id == b.block.id) continue;
      final hit = _overlap(a, b);
      if (hit == null) continue;
      final date = hit.later.date ?? hit.first.date;
      final key = '${hit.first.block.id}|${hit.later.block.id}|${hit.from}|${hit.to}|$date';
      final existing = found[key];
      if (existing == null) {
        found[key] = (
          first: hit.first,
          later: hit.later,
          from: hit.from,
          to: hit.to,
          firstEnd: hit.firstEnd,
          days: {hit.later.weekday},
        );
      } else {
        existing.days.add(hit.later.weekday);
      }
    }
  }
  return [
    for (final o in found.values)
      BlockOverlap(
        first: o.first.block,
        later: o.later.block,
        weekdays: o.days.toList()..sort(),
        // The date of the one-time block involved, if either is one.
        date: o.later.date ?? o.first.date,
        fromMinute: o.from,
        toMinute: o.to,
        firstEndMinute: o.firstEnd,
      ),
  ];
}

/// Where [a] and [b] overlap, in minutes of the later one's day, or null.
({BlockAiring first, BlockAiring later, int from, int to, int firstEnd})? _overlap(BlockAiring a, BlockAiring b) {
  final aDate = a.date;
  final bDate = b.date;
  // Two one-time blocks: only on their own dates.
  if (aDate != null && bDate != null) {
    final aStart = DateTime(aDate.year, aDate.month, aDate.day).add(Duration(minutes: a.startMinute));
    final bStart = DateTime(bDate.year, bDate.month, bDate.day).add(Duration(minutes: b.startMinute));
    final shift = bStart.difference(aStart).inMinutes;
    return _between(a, 0, b, shift);
  }
  // Otherwise on the week, wrapping from Sunday night into Monday.
  final aAt = (a.weekday - 1) * _day + a.startMinute;
  for (final wrap in const [0, -_week, _week]) {
    final bAt = (b.weekday - 1) * _day + b.startMinute + wrap;
    final hit = _between(a, 0, b, bAt - aAt);
    if (hit != null) return hit;
  }
  return null;
}

/// [a] starting at 0 and [b] starting [shift] minutes later (or earlier,
/// when negative): their overlap, if any.
({BlockAiring first, BlockAiring later, int from, int to, int firstEnd})? _between(
  BlockAiring a,
  int aAt,
  BlockAiring b,
  int shift,
) {
  final aEnd = aAt + a.minutes;
  final bEnd = shift + b.minutes;
  final from = aAt > shift ? aAt : shift;
  final to = aEnd < bEnd ? aEnd : bEnd;
  if (from >= to) return null;
  // The block that starts first keeps its time; the other one waits.
  final aFirst = aAt <= shift;
  final first = aFirst ? a : b;
  final later = aFirst ? b : a;
  final laterAt = aFirst ? shift : aAt;
  final firstEnd = aFirst ? aEnd : bEnd;
  return (
    first: first,
    later: later,
    from: later.startMinute,
    to: later.startMinute + (to - from),
    firstEnd: later.startMinute + (firstEnd - laterAt),
  );
}

/// [block] moved to start at [startMinute], on the same days or date.
ChannelBlock blockStartingAt(ChannelBlock block, int startMinute) {
  final r = block.recurrence;
  final date = r.date;
  final recurrence = date == null
      ? Recurrence.weekly(weekdays: r.weekdays, startMinute: startMinute)
      : Recurrence.once(date: date, startMinute: startMinute);
  return switch (block) {
    final MarathonBlock m => MarathonBlock(
      id: m.id,
      title: m.title,
      recurrence: recurrence,
      source: m.source,
      order: m.order,
      fromIndex: m.fromIndex,
      toIndex: m.toIndex,
    ),
    final TimeSlotBlock s => TimeSlotBlock(
      id: s.id,
      title: s.title,
      recurrence: recurrence,
      pool: s.pool,
      lengthMinutes: s.lengthMinutes,
    ),
  };
}
