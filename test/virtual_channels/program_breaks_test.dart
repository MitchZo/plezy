import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

ScheduleEntry episode(String key, int minutes) => ScheduleEntry(
  key: key,
  duration: Duration(minutes: minutes),
);
ScheduleEntry clip(String key, int seconds) => ScheduleEntry(
  key: key,
  duration: Duration(seconds: seconds),
);

final friday = DateTime.utc(2026, 12, 18);
DateTime fri(int hour, [int minute = 0, int second = 0]) => DateTime.utc(2026, 12, 18, hour, minute, second);

ChannelPlayout grid(
  List<ScheduleEntry> lineup, {
  ProgramStarts starts = ProgramStarts.halfHour,
  List<ScheduleEntry> filler = const [],
  List<PlayoutBlock> blocks = const [],
}) => ChannelPlayout(
  channelId: 'ch',
  lineup: Lineup(lineup, order: PoolOrder.inOrder),
  filler: Lineup(filler),
  programStarts: starts,
  blocks: blocks,
  utc: true,
);

List<ScheduledProgram> generate(ChannelPlayout p, DateTime from, DateTime until) => [
  for (final (program, _) in p.generate(PlayoutState(cursor: from), until)) program,
];

void main() {
  group('start marks', () {
    test('continuous has none', () {
      expect(nextStartMark(fri(10, 7), ProgramStarts.continuous, utc: true), isNull);
    });

    test('half hour rounds up to :00 or :30, keeping a time on a mark', () {
      expect(nextStartMark(fri(10, 7), ProgramStarts.halfHour, utc: true), fri(10, 30));
      expect(nextStartMark(fri(10, 30), ProgramStarts.halfHour, utc: true), fri(10, 30));
      expect(nextStartMark(fri(10, 30, 1), ProgramStarts.halfHour, utc: true), fri(11));
      expect(nextStartMark(fri(23, 45), ProgramStarts.halfHour, utc: true), DateTime.utc(2026, 12, 19));
    });

    test('hourly rounds up to :00', () {
      expect(nextStartMark(fri(10, 1), ProgramStarts.hourly, utc: true), fri(11));
      expect(nextStartMark(fri(10), ProgramStarts.hourly, utc: true), fri(10));
    });
  });

  group('grid scheduling', () {
    test('continuous channels keep airing back to back', () {
      final po = grid([episode('A', 22), episode('B', 22)], starts: ProgramStarts.continuous);
      final programs = generate(po, fri(10), fri(11));
      expect(programs.map((p) => p.start), [fri(10), fri(10, 22), fri(10, 44)]);
    });

    test('half-hour programs start on :00 and :30 and are never cut', () {
      final po = grid([episode('A', 22), episode('B', 44), episode('C', 22)]);
      final programs = generate(po, fri(10), fri(12));
      final shows = programs.where((p) => !p.isFiller).toList();
      expect(shows.map((p) => (p.entry.key, p.start, p.end)).take(3), [
        ('A', fri(10), fri(10, 22)),
        ('B', fri(10, 30), fri(11, 14)),
        ('C', fri(11, 30), fri(11, 52)),
      ]);
    });

    test('hourly programs start on the hour', () {
      final po = grid([episode('A', 22), episode('B', 75)], starts: ProgramStarts.hourly);
      final shows = generate(po, fri(10), fri(14)).where((p) => !p.isFiller).toList();
      expect(shows.map((p) => p.start).take(3), [fri(10), fri(11), fri(13)]);
    });

    test('a program ending exactly on a mark has no break', () {
      final po = grid([episode('A', 30), episode('B', 30)]);
      final programs = generate(po, fri(10), fri(11));
      expect(programs.map((p) => p.start), [fri(10), fri(10, 30)]);
      expect(programs.any((p) => p.isFiller), isFalse);
    });

    test('without filler the break is off air until the mark', () {
      final po = grid([episode('A', 22), episode('B', 22)]);
      final run = po.run(null, fri(10));
      expect(run.programAt(fri(10, 25)), isNull);
      expect(run.programAt(fri(10, 30))?.entry.key, 'B');
    });
  });

  group('break filler', () {
    test('fills the break with clips that fit, then leaves the rest off air', () {
      // 8 minutes of break; clips of 3, 3, 3 and 5 minutes.
      final po = grid(
        [episode('A', 22), episode('B', 22)],
        filler: [clip('c1', 180), clip('c2', 180), clip('c3', 180), clip('c4', 300)],
      );
      final programs = generate(po, fri(10), fri(10, 31));
      final clips = programs.where((p) => p.isFiller).toList();
      expect(clips, isNotEmpty);
      expect(clips.first.start, fri(10, 22));
      for (var i = 1; i < clips.length; i++) {
        expect(clips[i].start, clips[i - 1].end, reason: 'clips play back to back');
      }
      expect(clips.last.end.isAfter(fri(10, 30)), isFalse, reason: 'no clip runs into the next program');
      expect(clips.map((p) => p.entry.key).toSet(), hasLength(clips.length), reason: 'no clip repeats in a break');
      final next = programs.firstWhere((p) => !p.isFiller && p.entry.key == 'B');
      expect(next.start, fri(10, 30));
    });

    test('clips do not repeat until every clip has aired', () {
      final po = grid([episode('A', 25)], filler: [for (var i = 0; i < 6; i++) clip('c$i', 60)]);
      // Each 5-minute break airs five one-minute clips.
      final clips = generate(po, fri(10), fri(12)).where((p) => p.isFiller).map((p) => p.entry.key).toList();
      expect(clips.length, greaterThanOrEqualTo(12));
      for (var cycle = 0; cycle < 2; cycle++) {
        expect(clips.sublist(cycle * 6, cycle * 6 + 6).toSet(), hasLength(6), reason: 'cycle $cycle repeats a clip');
      }
    });

    test('a single short clip airs once in every break, never twice in one', () {
      // Every 8-minute break has room for the 2-minute clip four times.
      final po = grid([episode('A', 22)], filler: [clip('c1', 120)]);
      final clips = generate(po, fri(10), fri(12)).where((p) => p.isFiller).toList();
      expect(clips.map((p) => p.start), [fri(10, 22), fri(10, 52), fri(11, 22), fri(11, 52)]);
    });

    test('clips too long for any break never air', () {
      final po = grid([episode('A', 25)], filler: [clip('long', 600)]);
      expect(generate(po, fri(10), fri(12)).where((p) => p.isFiller), isEmpty);
    });

    test('tuning in mid-break joins the clip on air, and after the clips counts down', () {
      final po = grid([episode('A', 22), episode('B', 22)], filler: [clip('c1', 240)]);
      final run = po.run(null, fri(10));
      final onAir = run.programAt(fri(10, 24));
      expect(onAir?.isFiller, isTrue);
      expect(onAir?.offsetAt(fri(10, 24)), const Duration(minutes: 2));
      expect(run.programAt(fri(10, 27)), isNull, reason: 'the rest of the break is the countdown');
    });

    test('a block starting before the mark ends the break at its start', () {
      final block = PlayoutBlock.marathon(
        id: 'm',
        recurrence: const Recurrence.weekly(weekdays: [DateTime.friday], startMinute: 10 * 60 + 25),
        entries: [episode('M', 90)],
      );
      final po = grid([episode('A', 22)], filler: [clip('c1', 60)], blocks: [block]);
      final programs = generate(po, fri(10), fri(12));
      final marathon = programs.firstWhere((p) => p.blockId == 'm');
      expect(marathon.start, fri(10, 25));
      expect(programs.where((p) => p.isFiller && p.end.isAfter(fri(10, 25))), isEmpty);
    });
  });

  group('saved state', () {
    test('a run during a break saves and continues the same schedule', () {
      final po = grid(
        [for (var i = 0; i < 6; i++) episode('E$i', 22)],
        filler: [for (var i = 0; i < 5; i++) clip('c$i', 90)],
      );
      final first = po.run(null, fri(10));
      final restored = PlayoutState.fromJson(
        jsonDecode(jsonEncode(po.run(first.committed, fri(10, 23)).committed.toJson())),
      );
      final again = po.run(restored, fri(10, 23));
      String key(ScheduledProgram p) => '${p.start.toIso8601String()} ${p.entry.key}';
      final expected = first.between(fri(10, 23), fri(12)).map(key).toList();
      expect(again.between(fri(10, 23), fri(12)).map(key).toList(), expected);
    });

    test('switching a continuous channel to a grid never moves the program on air', () {
      final lineup = [episode('A', 22), episode('B', 22), episode('C', 22)];
      final continuous = grid(lineup, starts: ProgramStarts.continuous);
      final saved = continuous.run(null, fri(10)).committed;
      // B airs 10:22–10:44 back to back; at 10:30 the viewer moves to a grid.
      final atSwitch = continuous.run(saved, fri(10, 30)).committed;
      final gridded = grid(lineup).run(atSwitch, fri(10, 30));
      final onAir = gridded.programAt(fri(10, 30))!;
      expect((onAir.entry.key, onAir.start, onAir.end), ('B', fri(10, 22), fri(10, 44)));
      final next = gridded.programs.firstWhere((p) => p.entry.key == 'C');
      expect(next.start, fri(11));
    });

    test('a break saved on a grid ends when the channel goes back to continuous', () {
      final lineup = [episode('A', 22), episode('B', 22)];
      // At 10:24 the clip is on air: the saved state is in the 10:22–10:30 break.
      final gridded = grid(lineup, filler: [clip('c1', 240)]);
      final saved = gridded.run(gridded.run(null, fri(10)).committed, fri(10, 24)).committed;
      expect(saved.breakEnd, fri(10, 30));
      // Back to continuous (no grid, or now a movie channel), with no clips.
      final continuous = grid(lineup, starts: ProgramStarts.continuous).run(saved, fri(10, 24));
      final onAir = continuous.programAt(fri(10, 24))!;
      expect((onAir.entry.key, onAir.start), ('B', fri(10, 22)), reason: 'no dead air until the old mark');
      expect(continuous.committed.breakEnd, isNull);
    });
  });
}
