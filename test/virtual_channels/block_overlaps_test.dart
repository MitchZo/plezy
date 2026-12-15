import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/block_overlaps.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

TimeSlotBlock slot(String id, List<int> days, int hour, int minutes, {int minute = 0}) => TimeSlotBlock(
  id: id,
  title: id,
  recurrence: Recurrence.weekly(weekdays: days, startMinute: hour * 60 + minute),
  pool: const ContentPool(),
  lengthMinutes: minutes,
);

MarathonBlock marathon(String id, Recurrence recurrence) => MarathonBlock(
  id: id,
  title: id,
  recurrence: recurrence,
  source: const CollectionSource(serverId: 'srv', itemId: '42', title: 'Die Hard'),
);

/// Like the week schedule: blocks whose length isn't known are not checked.
List<BlockOverlap> overlaps(List<ChannelBlock> blocks, [Map<String, int> lengths = const {}]) {
  Duration? lengthOf(ChannelBlock block) => switch (block) {
    TimeSlotBlock(:final length) => length,
    MarathonBlock(:final id) => lengths[id] == null ? null : Duration(minutes: lengths[id]!),
  };
  return findOverlaps(
    blockAirings([
      for (final block in blocks)
        if (lengthOf(block) != null) block,
    ], lengthOf),
  );
}

void main() {
  test('a block starting while another airs overlaps it, with a fix after the first ends', () {
    final found = overlaps([
      slot('cartoons', [DateTime.saturday], 6, 240),
      slot('movie', [DateTime.saturday], 9, 120),
    ]);
    expect(found, hasLength(1));
    final overlap = found.single;
    expect(overlap.first.id, 'cartoons');
    expect(overlap.later.id, 'movie');
    expect(overlap.weekdays, [DateTime.saturday]);
    expect((overlap.fromMinute, overlap.toMinute), (9 * 60, 10 * 60));
    expect(overlap.fixStartMinute, 10 * 60);
  });

  test('back-to-back blocks and a block on several days do not overlap', () {
    expect(
      overlaps([
        slot('a', [1, 2, 3, 4, 5, 6, 7], 6, 240),
        slot('b', [DateTime.saturday], 10, 60),
      ]),
      isEmpty,
    );
  });

  test('a marathon running past midnight overlaps the next morning', () {
    final found = overlaps(
      [
        marathon('die-hard', const Recurrence.weekly(weekdays: [DateTime.friday], startMinute: 20 * 60)),
        slot('late', [DateTime.saturday], 0, 60, minute: 30),
      ],
      {'die-hard': 330},
    );
    expect(found.single.weekdays, [DateTime.saturday]);
    expect((found.single.fromMinute, found.single.toMinute), (30, 90));
    expect(found.single.fixStartMinute, 90);
  });

  test('Sunday night wraps into Monday morning', () {
    final found = overlaps([
      slot('sunday', [DateTime.sunday], 23, 180),
      slot('monday', [DateTime.monday], 1, 60),
    ]);
    expect(found.single.first.id, 'sunday');
    expect(found.single.weekdays, [DateTime.monday]);
  });

  test('a marathon of unknown length is not checked', () {
    expect(
      overlaps([
        marathon('unknown', const Recurrence.weekly(weekdays: [DateTime.friday], startMinute: 20 * 60)),
        slot('late', [DateTime.friday], 20, 60, minute: 30),
      ]),
      isEmpty,
    );
  });

  test('the same overlap on several days is one, listing the days', () {
    final found = overlaps([
      slot('a', [DateTime.saturday, DateTime.sunday], 9, 120),
      slot('b', [DateTime.saturday, DateTime.sunday], 10, 60),
    ]);
    expect(found.single.weekdays, [DateTime.saturday, DateTime.sunday]);
  });

  test('a one-time block overlaps a weekly one on its date', () {
    final found = overlaps(
      [
        marathon('nye', Recurrence.once(date: DateTime(2026, 12, 31), startMinute: 20 * 60)),
        slot('thursday', [DateTime.thursday], 22, 60),
      ],
      {'nye': 360},
    );
    expect(found.single.later.id, 'thursday');
    expect(found.single.date, DateTime(2026, 12, 31));
  });

  test('no fix when the first block ends after midnight', () {
    final found = overlaps([
      slot('late', [DateTime.friday], 22, 180),
      slot('later', [DateTime.friday], 23, 30),
    ]);
    expect(found.single.fixStartMinute, isNull);
  });

  test('moving a block keeps its days and everything else', () {
    final block = slot('movie', [DateTime.saturday, DateTime.sunday], 9, 120);
    final moved = blockStartingAt(block, 10 * 60) as TimeSlotBlock;
    expect(moved.recurrence.weekdays, [DateTime.saturday, DateTime.sunday]);
    expect(moved.recurrence.startMinute, 600);
    expect((moved.id, moved.title, moved.lengthMinutes), ('movie', 'movie', 120));
  });
}
