import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/seasons.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

List<ScheduleEntry> entries(String prefix, int count, int minutes) => [
  for (var i = 0; i < count; i++) ScheduleEntry(key: '$prefix$i', duration: Duration(minutes: minutes)),
];

SeasonalLineup lineup(
  String id,
  String prefix,
  (int, int) from,
  (int, int) to, {
  bool holiday = false,
  bool mixIn = false,
}) => SeasonalLineup(
  id: id,
  lineup: Lineup(entries(prefix, 10, 60), order: PoolOrder.inOrder),
  fromMonth: from.$1,
  fromDay: from.$2,
  toMonth: to.$1,
  toDay: to.$2,
  holiday: holiday,
  mixIn: mixIn,
);

void main() {
  group('isInYearWindow', () {
    test('a window inside one year', () {
      expect(isInYearWindow(10, 15, 10, 1, 10, 31), isTrue);
      expect(isInYearWindow(11, 1, 10, 1, 10, 31), isFalse);
    });

    test('a window that wraps past the new year', () {
      expect(isInYearWindow(12, 20, 12, 1, 2, 29), isTrue);
      expect(isInYearWindow(1, 10, 12, 1, 2, 29), isTrue);
      expect(isInYearWindow(2, 28, 12, 1, 2, 29), isTrue);
      expect(isInYearWindow(3, 1, 12, 1, 2, 29), isFalse);
    });
  });

  group('matching', () {
    test('words match whole words and phrases, ignoring case', () {
      final elf = testMediaItem(id: '1', title: 'Elf', summary: "Raised at the North Pole by Santa's elves.");
      final band = testMediaItem(id: '2', title: 'Supernatural', summary: 'Santana plays guitar.');
      expect(mentionsAny(elf, ['santa']), isTrue);
      expect(mentionsAny(elf, ['north pole']), isTrue);
      expect(mentionsAny(band, ['santa']), isFalse);
    });

    test('a tag or genre matches, and left-out items never do', () {
      final item = testMediaItem(id: '3', title: 'Scary', labels: ['Halloween']);
      const halloween = SeasonEntry(
        id: 'h',
        name: 'Halloween',
        fromMonth: 10,
        fromDay: 1,
        toMonth: 10,
        toDay: 31,
        tags: ['halloween'],
      );
      expect(seasonMatches(halloween, item), isTrue);
      expect(seasonMatches(halloween.copyWith(excluded: [item.globalKey]), item), isFalse);
    });

    test('suggested seasons cover every day of the year', () {
      final plan = SeasonalPlan(entries: suggestedSeasons());
      for (var day = DateTime(2024); day.year == 2024; day = day.add(const Duration(days: 1))) {
        expect(seasonOn(plan, day), isNotNull, reason: '$day');
      }
      expect(seasonOn(plan, DateTime(2026, 12, 14))?.id, SeasonIds.christmas);
      expect(seasonOn(plan, DateTime(2026, 12, 26))?.id, SeasonIds.winter);
      expect(seasonOn(plan, DateTime(2026, 11, 25))?.id, SeasonIds.fall);
    });
  });

  group('holiday episodes', () {
    // Episodes need a running time: a lineup skips anything it cannot schedule.
    final regular = testMediaItem(
      id: 'e1',
      kind: MediaKind.episode,
      title: 'The Pilot',
      grandparentTitle: 'Cheers',
      durationMs: 22 * 60000,
    );
    final xmas = testMediaItem(
      id: 'e2',
      kind: MediaKind.episode,
      title: 'Christmas Cheers',
      grandparentTitle: 'Cheers',
      durationMs: 22 * 60000,
    );

    test('are found and saved for their holiday', () {
      final lineups = holidayEpisodeLineups([regular, xmas], const HolidayEpisodes(enabled: true), PoolOrder.inOrder);
      final allYear = lineups.firstWhere((l) => l.id == 'all-year');
      final christmas = lineups.firstWhere((l) => l.id.endsWith(SeasonIds.christmas));
      expect(allYear.lineup.entries.map((e) => e.key), [regular.globalKey]);
      expect(christmas.lineup.entries.map((e) => e.key), [xmas.globalKey]);
      expect(christmas.mixIn, isTrue);
    });

    test('stay in the regular rotation when not saved', () {
      final lineups = holidayEpisodeLineups(
        [regular, xmas],
        const HolidayEpisodes(enabled: true, saveForHoliday: false),
        PoolOrder.inOrder,
      );
      expect(lineups.first.lineup.entries, hasLength(2));
    });

    test('a left-out episode is not a holiday episode', () {
      final found = holidayEpisodesOf([xmas], HolidayEpisodes(enabled: true, excluded: [xmas.globalKey]));
      expect(found.values.every((list) => list.isEmpty), isTrue);
    });
  });

  group('playout with seasons', () {
    final seasons = [
      lineup('fall', 'F', (9, 1), (11, 30)),
      lineup('winter', 'W', (12, 1), (2, 29)),
      lineup('spring', 'S', (3, 1), (8, 31)),
      lineup('christmas', 'X', (12, 1), (12, 25), holiday: true),
      lineup('thanksgiving', 'T', (11, 20), (11, 30), holiday: true, mixIn: true),
    ];
    ChannelPlayout playout() =>
        ChannelPlayout(channelId: 'ch', lineup: Lineup(const []), seasons: seasons, utc: true);

    test('plays the season of the day', () {
      final run = playout().run(null, DateTime.utc(2026, 10, 5, 20));
      expect(run.programAt(DateTime.utc(2026, 10, 5, 20))!.entry.key, startsWith('F'));
    });

    test('a take-over holiday plays alone', () {
      final run = playout().run(null, DateTime.utc(2026, 12, 14, 20));
      final keys = run.programs.where((p) => p.start.day == 14).map((p) => p.entry.key);
      expect(keys, everyElement(startsWith('X')));
    });

    test('a mix-in holiday takes turns with its season', () {
      final run = playout().run(null, DateTime.utc(2026, 11, 22, 10), until: DateTime.utc(2026, 11, 22, 16));
      final keys = [for (final p in run.programs.take(4)) p.entry.key[0]];
      expect(keys.toSet(), {'F', 'T'});
      expect(keys[0] != keys[1], isTrue);
    });

    test("a mixed-in holiday does not disturb the season's own order", () {
      final run = playout().run(null, DateTime.utc(2026, 11, 19, 20), until: DateTime.utc(2026, 11, 21));
      final fall = [
        for (final p in run.programs)
          if (p.entry.key.startsWith('F')) int.parse(p.entry.key.substring(1)),
      ];
      expect(fall.length, greaterThan(10));
      for (var i = 1; i < fall.length; i++) {
        expect(fall[i], (fall[i - 1] + 1) % 10, reason: 'fall episode ${fall[i]} after ${fall[i - 1]}');
      }
      expect(run.programs.any((p) => p.entry.key.startsWith('T')), isTrue);
    });
  });
}
