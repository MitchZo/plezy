import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

ScheduleEntry entry(String key, int minutes) => ScheduleEntry(key: key, duration: Duration(minutes: minutes));

List<ScheduleEntry> entries(String prefix, int count, int minutes) => [
  for (var i = 0; i < count; i++) entry('$prefix$i', minutes),
];

// 2026-12-18 is a Friday; 2026-12-19 a Saturday.
final friday = DateTime.utc(2026, 12, 18);

DateTime sat(int hour, [int minute = 0]) => DateTime.utc(2026, 12, 19, hour, minute);

const saturday6am = Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 6 * 60);

PlayoutBlock cartoonSlot({PoolOrder order = PoolOrder.inOrder}) => PlayoutBlock.timeSlot(
  id: 'cartoons',
  recurrence: saturday6am,
  lineup: Lineup(entries('E', 20, 22), order: order),
  slotLength: const Duration(hours: 4),
);

PlayoutBlock lotrMarathon() => PlayoutBlock.marathon(
  id: 'lotr',
  recurrence: const Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 12 * 60),
  entries: [entry('M1', 178), entry('M2', 179), entry('M3', 201)],
);

ChannelPlayout playout(Lineup lineup, {List<PlayoutBlock> blocks = const []}) =>
    ChannelPlayout(channelId: 'ch', lineup: lineup, blocks: blocks, utc: true);

List<ScheduledProgram> generate(ChannelPlayout p, DateTime from, DateTime until) => [
  for (final (program, _) in p.generate(PlayoutState(cursor: from), until)) program,
];

/// A short [ChannelPlayout.maxIdle], to test restarts without months of schedule.
const _shortIdle = Duration(hours: 12);

void main() {
  group('rotation', () {
    test('a shuffled pool airs every item once before any repeats', () {
      final po = playout(Lineup(entries('S', 7, 30)));
      final keys = generate(po, friday, friday.add(const Duration(minutes: 35 * 30))).map((p) => p.entry.key).toList();
      expect(keys, hasLength(35));
      for (var cycle = 0; cycle < 5; cycle++) {
        final chunk = keys.sublist(cycle * 7, cycle * 7 + 7);
        expect(chunk.toSet(), hasLength(7), reason: 'cycle $cycle repeats an item');
      }
      for (var i = 1; i < keys.length; i++) {
        expect(keys[i], isNot(keys[i - 1]), reason: 'item $i repeats the one before');
      }
    });

    test('an in-order pool loops from the top', () {
      final po = playout(Lineup(entries('E', 4, 22), order: PoolOrder.inOrder));
      final keys = generate(po, friday, friday.add(const Duration(minutes: 8 * 22))).map((p) => p.entry.key);
      expect(keys, ['E0', 'E1', 'E2', 'E3', 'E0', 'E1', 'E2', 'E3']);
    });

    test('items added or removed mid-cycle never cause a repeat', () {
      final before = playout(Lineup(entries('S', 6, 30)));
      final first = before.run(null, friday);
      final aired = first.programs.take(2).map((p) => p.entry.key).toSet();
      final now = first.programs[2].start.add(const Duration(minutes: 1));
      final second = before.run(first.committed, now);
      // Two items have aired; remove one that has not, and add a new one.
      final removed = entries('S', 6, 30).map((e) => e.key).firstWhere((k) => !aired.contains(k));
      final changed = playout(
        Lineup([...entries('S', 6, 30).where((e) => e.key != removed), entry('NEW', 30)]),
      );
      final rest = changed.run(second.committed, now).programs.take(4).map((p) => p.entry.key).toList();
      expect(rest.toSet(), hasLength(4));
      expect(rest.toSet().intersection(aired), isEmpty);
      expect(rest, contains('NEW'));
      expect(rest, isNot(contains(removed)));
    });
  });

  group('saved state', () {
    test('a later run continues the same schedule', () {
      final po = playout(Lineup(entries('S', 9, 45)));
      final first = po.run(null, friday);
      final later = friday.add(const Duration(hours: 3, minutes: 10));
      final second = po.run(first.committed, later);
      expect(second.programAt(later)!.entry.key, first.programAt(later)!.entry.key);
      expect(second.programAt(later)!.start, first.programAt(later)!.start);
    });

    test('after a very long idle the channel restarts now, keeping its rotation', () {
      final po = ChannelPlayout(channelId: 'ch', lineup: Lineup(entries('S', 5, 30)), maxIdle: _shortIdle, utc: true);
      final first = po.run(null, friday);
      final second = po.run(first.committed, friday.add(const Duration(minutes: 45)));
      final aired = first.programAt(friday)!.entry.key;

      final now = friday.add(const Duration(days: 3));
      final restarted = po.run(second.committed, now);
      expect(restarted.programAt(now)!.start, now);
      expect(restarted.programs.take(4).map((p) => p.entry.key), isNot(contains(aired)));
    });

    test('after a very long idle, the program that was on last does not come back on', () {
      final po = ChannelPlayout(channelId: 'ch', lineup: Lineup(entries('S', 5, 30)), maxIdle: _shortIdle, utc: true);
      final first = po.run(null, friday);
      final watchedAt = friday.add(const Duration(minutes: 45));
      final second = po.run(first.committed, watchedAt);
      final onLast = second.programAt(watchedAt)!.entry.key;

      final now = friday.add(const Duration(hours: 20));
      final restarted = po.run(second.committed, now);
      expect(restarted.programAt(now)!.start, now);
      expect(restarted.programAt(now)!.entry.key, isNot(onLast));
      expect(restarted.programs.take(3).map((p) => p.entry.key), isNot(contains(onLast)));
    });

    test('while the TV is off the channel keeps airing, like broadcast TV', () {
      final po = playout(Lineup(entries('S', 7, 30)));
      final first = po.run(null, friday);
      // Back three days later: the same schedule as if it had never stopped.
      final now = friday.add(const Duration(days: 3, minutes: 10));
      final back = po.run(first.committed, now);
      final straight = generate(po, friday, now.add(const Duration(minutes: 1)));
      expect(back.programAt(now)!.entry.key, straight.last.entry.key);
      expect(back.programAt(now)!.start, straight.last.start);
      expect(back.programAt(now)!.start.isBefore(now), isTrue);
    });

    test('a saved state continues the same shuffle after loading', () {
      final po = playout(Lineup(entries('S', 40, 30)));
      final first = po.run(null, friday);
      final later = friday.add(const Duration(hours: 7, minutes: 10));
      final inMemory = po.run(first.committed, later);
      final reloaded = po.run(PlayoutState.fromJson(jsonDecode(jsonEncode(first.committed.toJson())))!, later);
      expect(
        reloaded.programs.take(20).map((p) => p.entry.key),
        inMemory.programs.take(20).map((p) => p.entry.key),
      );

      // Mid-cycle too, after several saves and loads.
      var state = first.committed;
      var at = friday;
      for (var i = 0; i < 6; i++) {
        at = at.add(const Duration(hours: 3));
        final run = po.run(PlayoutState.fromJson(jsonDecode(jsonEncode(state.toJson())))!, at);
        state = run.committed;
      }
      final straight = generate(po, friday, at.add(const Duration(minutes: 1)));
      final stepped = po.run(PlayoutState.fromJson(jsonDecode(jsonEncode(state.toJson())))!, at);
      expect(stepped.programAt(at)!.entry.key, straight.last.entry.key);
      // 37 programs from a 40-item pool: no repeats.
      final keys = [for (final p in straight) p.entry.key];
      expect(keys.toSet(), hasLength(keys.length));
    });

    test('a saved rotation keeps fingerprints, not item keys or the shuffle', () {
      final long = [for (var i = 0; i < 500; i++) entry('${'f' * 40}:item-$i', 30)];
      final po = playout(Lineup(long));
      // The state just before the 250th program: 249 items aired.
      final steps = po.generate(PlayoutState(cursor: friday), friday.add(const Duration(minutes: 250 * 30)));
      final json = jsonEncode(steps.last.$2.toJson());
      // Only the last item aired is kept as its whole key.
      expect(RegExp('item-').allMatches(json), hasLength(1));
      // About 13 bytes an aired item (the old way kept ~50 for each of all 500).
      expect(json.length, lessThan(249 * 13 + 300));
    });

    test('a rotation saved by an older version carries on without repeats', () {
      final po = playout(Lineup(entries('S', 6, 30)));
      final legacy = {
        'cursor': friday.millisecondsSinceEpoch,
        'rotations': {
          'lineup': {
            'cycle': 0,
            'lastKey': 'S2',
            'remaining': ['S4', 'S0', 'S5'],
            'aired': ['S1', 'S3', 'S2'],
          },
        },
      };
      final run = po.run(PlayoutState.fromJson(legacy), friday);
      final next = run.programs.take(3).map((p) => p.entry.key).toSet();
      expect(next, {'S0', 'S4', 'S5'});
    });

    test('round-trips through JSON', () {
      final po = playout(Lineup(entries('S', 5, 30)), blocks: [cartoonSlot()]);
      final first = po.run(null, sat(7));
      final state = po.run(first.committed, sat(8)).committed;
      expect(state.rotations, isNotEmpty);
      final copy = PlayoutState.fromJson(state.toJson())!;
      expect(copy.toJson(), state.toJson());
    });

    test('times restored from storage come out on the device clock', () {
      final po = ChannelPlayout(channelId: 'ch', lineup: Lineup(entries('S', 5, 30)));
      final now = DateTime(2026, 12, 18, 20);
      final first = po.run(null, now);
      final restored = PlayoutState.fromJson(first.committed.toJson())!;
      expect(restored.cursor.isUtc, isTrue);

      final later = now.add(const Duration(minutes: 40));
      final second = po.run(restored, later);
      expect(second.programs, isNotEmpty);
      expect(second.programs.every((p) => !p.start.isUtc && !p.end.isUtc), isTrue);
      expect(second.programAt(later)!.start, first.programAt(later)!.start);
    });
  });

  group('time slots', () {
    test('fill their window and finish the last episode', () {
      final po = playout(Lineup(entries('MOV', 10, 60)), blocks: [cartoonSlot()]);
      final programs = generate(po, friday, DateTime.utc(2026, 12, 27));
      final firstSaturday = [
        for (final p in programs)
          if (p.source == ProgramSource.timeSlot && p.start.day == 19) p,
      ];
      // 22-minute episodes from 6:00: the 11th starts at 9:40 and ends 10:02.
      expect(firstSaturday.map((p) => p.entry.key), [for (var i = 0; i < 11; i++) 'E$i']);
      expect(firstSaturday.first.start, sat(6));
      expect(firstSaturday.last.end, sat(10, 2));

      final afterSlot = programs.firstWhere((p) => !p.start.isBefore(sat(10, 2)));
      expect(afterSlot.source, ProgramSource.lineup);
      expect(afterSlot.start, sat(10, 2));
    });

    test('pick up next week where they stopped', () {
      final po = playout(Lineup(entries('MOV', 10, 60)), blocks: [cartoonSlot()]);
      final programs = generate(po, friday, DateTime.utc(2026, 12, 27));
      final secondSaturday = [
        for (final p in programs)
          if (p.source == ProgramSource.timeSlot && p.start.day == 26) p,
      ];
      expect(secondSaturday.first.entry.key, 'E11');
      // The movie before it may run a few minutes over, delaying the slot.
      final delay = secondSaturday.first.start.difference(DateTime.utc(2026, 12, 26, 6));
      expect(delay, greaterThanOrEqualTo(Duration.zero));
      expect(delay, lessThanOrEqualTo(const Duration(minutes: 10)));
    });

    test('a shuffled slot never repeats an episode before all 20 have aired', () {
      final po = playout(Lineup(entries('MOV', 10, 60)), blocks: [cartoonSlot(order: PoolOrder.shuffle)]);
      final slot = [
        for (final p in generate(po, friday, DateTime.utc(2027, 1, 2)))
          if (p.source == ProgramSource.timeSlot) p.entry.key,
      ];
      expect(slot.length, greaterThanOrEqualTo(20));
      expect(slot.take(20).toSet(), hasLength(20));
    });

    test('the lineup pauses during a slot and resumes with its next item', () {
      final po = playout(Lineup(entries('A', 100, 60), order: PoolOrder.inOrder), blocks: [cartoonSlot()]);
      final lineup = [
        for (final p in generate(po, friday, sat(12)))
          if (p.source == ProgramSource.lineup) p,
      ];
      final beforeSlot = lineup.lastWhere((p) => p.end == sat(6));
      final afterSlot = lineup.firstWhere((p) => p.start == sat(10, 2));
      expect(beforeSlot.entry.key, 'A29');
      expect(afterSlot.entry.key, 'A30');
    });

    test('before a slot, only items that end in time may start', () {
      final po = playout(Lineup([entry('X', 90), entry('Y', 30), entry('Z', 90)]), blocks: [cartoonSlot()]);
      final programs = generate(po, sat(5, 20), sat(7));
      final beforeSlot = programs.where((p) => p.source == ProgramSource.lineup).toList();
      expect(beforeSlot.map((p) => p.entry.key), ['Y']);
      expect(beforeSlot.single.end, sat(5, 50));
      final slotStart = programs.firstWhere((p) => p.source == ProgramSource.timeSlot).start;
      expect(slotStart, sat(6));
    });

    test('an item running up to 10 minutes over delays the slot instead of being cut', () {
      final po = playout(Lineup(entries('L', 10, 65), order: PoolOrder.inOrder), blocks: [cartoonSlot()]);
      final programs = generate(po, sat(5), sat(12));
      expect(programs.first.end, sat(6, 5));
      final slot = programs.where((p) => p.source == ProgramSource.timeSlot).toList();
      expect(slot.first.start, sat(6, 5));
      // The window still closes at 10:00: episodes start until then.
      expect(slot, hasLength(11));
    });
  });

  group('marathons', () {
    test('play in order and hand back to the lineup', () {
      final po = playout(Lineup(entries('A', 100, 60), order: PoolOrder.inOrder), blocks: [lotrMarathon()]);
      final programs = generate(po, friday, sat(23));
      final marathon = programs.where((p) => p.source == ProgramSource.marathon).toList();
      expect(marathon.map((p) => p.entry.key), ['M1', 'M2', 'M3']);
      expect(marathon.first.start, sat(12));
      expect(marathon.last.end, sat(21, 18));
      final after = programs.firstWhere((p) => p.start == sat(21, 18));
      expect(after.source, ProgramSource.lineup);
    });

    test('joining mid-marathon starts the movie on air partway in', () {
      final po = playout(Lineup(entries('A', 10, 60)), blocks: [lotrMarathon()]);
      final now = sat(15);
      final program = po.run(null, now).programAt(now)!;
      expect(program.entry.key, 'M2');
      expect(program.offsetAt(now), const Duration(minutes: 2));
    });

    test('the earlier of two overlapping blocks wins', () {
      final later = PlayoutBlock.timeSlot(
        id: 'later',
        recurrence: const Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 13 * 60),
        lineup: Lineup(entries('L', 5, 30)),
        slotLength: const Duration(hours: 1),
      );
      final po = playout(Lineup(entries('A', 30, 60)), blocks: [lotrMarathon(), later]);
      final programs = generate(po, sat(0), DateTime.utc(2026, 12, 20));
      expect(programs.where((p) => p.blockId == 'later'), isEmpty);
    });

    test('list their next airings', () {
      final po = playout(Lineup(entries('A', 3, 60)), blocks: [lotrMarathon()]);
      expect(po.nextAirings('lotr', DateTime.utc(2026, 12, 13)), [
        sat(12),
        DateTime.utc(2026, 12, 26, 12),
        DateTime.utc(2027, 1, 2, 12),
      ]);
    });
  });

  test('a one-off block airs once, on its date', () {
    final once = PlayoutBlock.marathon(
      id: 'bttf',
      recurrence: Recurrence.once(date: DateTime(2027, 1, 3), startMinute: 14 * 60),
      entries: [entry('B1', 116), entry('B2', 108), entry('B3', 118)],
    );
    final po = playout(Lineup(entries('A', 30, 60)), blocks: [once]);
    final programs = generate(po, DateTime.utc(2027, 1, 3), DateTime.utc(2027, 1, 12));
    final marathon = programs.where((p) => p.blockId == 'bttf').toList();
    expect(marathon, hasLength(3));
    expect(marathon.first.start, DateTime.utc(2027, 1, 3, 14));
    expect(marathon.last.end, DateTime.utc(2027, 1, 3, 19, 42));
  });

  test('an empty lineup is off air outside its blocks', () {
    final po = playout(Lineup(const []), blocks: [cartoonSlot()]);
    final programs = generate(po, friday, DateTime.utc(2026, 12, 20));
    expect(programs, isNotEmpty);
    expect(programs.every((p) => p.source == ProgramSource.timeSlot), isTrue);
    expect(po.run(null, friday).programAt(friday), isNull);
  });
}
