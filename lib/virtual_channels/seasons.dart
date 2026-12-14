/// Seasons and holidays: the suggested ones, how a movie or episode is
/// matched to one, and how a channel's items are split into the lineups the
/// schedule switches between through the year.
library;

import '../i18n/strings.g.dart';
import '../media/media_item.dart';
import 'channel_schedule.dart';
import 'lineup_resolver.dart';
import 'virtual_channel.dart';

/// Ids of the suggested seasons and holidays.
abstract final class SeasonIds {
  static const winter = 'winter';
  static const spring = 'spring';
  static const summer = 'summer';
  static const fall = 'fall';
  static const halloween = 'halloween';
  static const thanksgiving = 'thanksgiving';
  static const christmas = 'christmas';
}

/// The suggested seasons (covering the whole year) and holidays for a new
/// seasonal channel. Starting points: every one can be changed.
List<SeasonEntry> suggestedSeasons() {
  final vc = t.virtualChannels;
  return [
    SeasonEntry(
      id: SeasonIds.winter,
      name: vc.seasonWinter,
      fromMonth: 12,
      fromDay: 1,
      toMonth: 2,
      toDay: 29,
      tags: const ['Winter'],
      words: const ['winter', 'snow', 'snowman', 'blizzard', 'ski', 'sled'],
    ),
    SeasonEntry(
      id: SeasonIds.spring,
      name: vc.seasonSpring,
      fromMonth: 3,
      fromDay: 1,
      toMonth: 5,
      toDay: 31,
      tags: const ['Spring'],
      words: const ['spring', 'easter', 'prom'],
    ),
    SeasonEntry(
      id: SeasonIds.summer,
      name: vc.seasonSummer,
      fromMonth: 6,
      fromDay: 1,
      toMonth: 8,
      toDay: 31,
      tags: const ['Summer', 'Baseball'],
      words: const ['summer', 'baseball', 'summer camp', 'beach', 'vacation'],
    ),
    SeasonEntry(
      id: SeasonIds.fall,
      name: vc.seasonFall,
      fromMonth: 9,
      fromDay: 1,
      toMonth: 11,
      toDay: 30,
      tags: const ['Fall', 'Football'],
      words: const ['autumn', 'football', 'harvest'],
    ),
    ...suggestedHolidays(),
  ];
}

/// The suggested holidays: Halloween and Christmas take over their season,
/// Thanksgiving mixes in.
List<SeasonEntry> suggestedHolidays() {
  final vc = t.virtualChannels;
  return [
    SeasonEntry(
      id: SeasonIds.halloween,
      name: vc.holidayHalloween,
      fromMonth: 10,
      fromDay: 1,
      toMonth: 10,
      toDay: 31,
      holiday: true,
      tags: const ['Halloween'],
      words: const ['halloween', 'trick or treat', 'treehouse of horror'],
    ),
    SeasonEntry(
      id: SeasonIds.thanksgiving,
      name: vc.holidayThanksgiving,
      fromMonth: 11,
      fromDay: 20,
      toMonth: 11,
      toDay: 30,
      holiday: true,
      mixIn: true,
      tags: const ['Thanksgiving'],
      words: const ['thanksgiving'],
    ),
    SeasonEntry(
      id: SeasonIds.christmas,
      name: vc.holidayChristmas,
      fromMonth: 12,
      fromDay: 1,
      toMonth: 12,
      toDay: 25,
      holiday: true,
      tags: const ['Christmas'],
      words: const ['christmas', 'xmas', 'santa claus', 'north pole'],
    ),
  ];
}

final _patterns = <String, RegExp>{};

/// Whether [item]'s title or description mentions one of [words]: whole
/// words or phrases, ignoring case ("santa" finds "Santa's sleigh" but not
/// "Santana").
bool mentionsAny(MediaItem item, List<String> words) {
  if (words.isEmpty) return false;
  final text = '${item.title ?? ''}\n${item.summary ?? ''}'.toLowerCase();
  if (text.trim().isEmpty) return false;
  for (final word in words) {
    final w = word.trim().toLowerCase();
    if (w.isEmpty) continue;
    final pattern = _patterns.putIfAbsent(
      w,
      () => RegExp('(^|[^\\p{L}\\p{N}])${RegExp.escape(w)}(?=\$|[^\\p{L}\\p{N}])', unicode: true),
    );
    if (pattern.hasMatch(text)) return true;
  }
  return false;
}

/// Whether [item] belongs to [entry] by one of its tags or genres, or by a
/// word in its title or description. Items [entry] leaves out never do.
bool seasonMatches(SeasonEntry entry, MediaItem item) {
  if (entry.excluded.contains(item.globalKey)) return false;
  final names = {
    for (final name in [...?item.labels, ...?item.genres]) name.toLowerCase(),
  };
  if (entry.tags.any((tag) => names.contains(tag.toLowerCase()))) return true;
  if (entry.genres.any((genre) => names.contains(genre.toLowerCase()))) return true;
  return mentionsAny(item, entry.words);
}

/// The movies and episodes of [candidates] that [entry] plays, in their
/// order, plus [listed] (its collections and picked movies), without doubles.
List<MediaItem> seasonItems(SeasonEntry entry, List<MediaItem> candidates, {List<MediaItem> listed = const []}) {
  final seen = <String>{};
  return [
    for (final item in [...listed, ...candidates])
      if ((listed.contains(item) ? !entry.excluded.contains(item.globalKey) : seasonMatches(entry, item)) &&
          seen.add(item.globalKey))
        item,
  ];
}

/// The holiday episodes of a show channel, by holiday id: the episodes of
/// [items] that a suggested holiday's words or tags find, except those
/// [settings] leaves out. An episode found by two holidays goes to the
/// first.
Map<String, List<MediaItem>> holidayEpisodesOf(List<MediaItem> items, HolidayEpisodes settings) {
  final holidays = suggestedHolidays();
  final result = {for (final h in holidays) h.id: <MediaItem>[]};
  for (final item in items) {
    if (item.grandparentTitle == null || settings.excluded.contains(item.globalKey)) continue;
    for (final holiday in holidays) {
      if (seasonMatches(holiday, item)) {
        result[holiday.id]!.add(item);
        break;
      }
    }
  }
  return result;
}

/// The lineups a show channel with holiday episodes switches between: its
/// regular episodes all year (without the holiday ones, when they are saved
/// for their holiday), and each holiday's episodes mixed in on its dates.
List<SeasonalLineup> holidayEpisodeLineups(
  List<MediaItem> items,
  HolidayEpisodes settings,
  PoolOrder order,
) {
  final byHoliday = holidayEpisodesOf(items, settings);
  final holidayKeys = {
    for (final list in byHoliday.values)
      for (final item in list) item.globalKey,
  };
  final regular = settings.saveForHoliday
      ? [
          for (final item in items)
            if (!holidayKeys.contains(item.globalKey)) item,
        ]
      : items;
  return [
    SeasonalLineup(
      id: 'all-year',
      lineup: Lineup([for (final item in regular) scheduleEntryFor(item)], order: order),
      fromMonth: 1,
      fromDay: 1,
      toMonth: 12,
      toDay: 31,
    ),
    for (final holiday in suggestedHolidays())
      if (byHoliday[holiday.id]!.isNotEmpty)
        SeasonalLineup(
          id: 'holiday-episodes:${holiday.id}',
          lineup: Lineup([for (final item in byHoliday[holiday.id]!) scheduleEntryFor(item)], order: order),
          fromMonth: holiday.fromMonth,
          fromDay: holiday.fromDay,
          toMonth: holiday.toMonth,
          toDay: holiday.toDay,
          holiday: true,
          mixIn: true,
        ),
  ];
}

/// [plan]'s seasons and holidays as lineups, from each one's items.
List<SeasonalLineup> seasonalLineups(
  SeasonalPlan plan,
  Map<String, List<MediaItem>> itemsById,
  PoolOrder order,
) => [
  for (final entry in plan.entries)
    SeasonalLineup(
      id: entry.id,
      lineup: Lineup([
        for (final item in order == PoolOrder.releaseDate
            ? sortByRelease(itemsById[entry.id] ?? const [])
            : itemsById[entry.id] ?? const <MediaItem>[])
          scheduleEntryFor(item),
      ], order: order),
      fromMonth: entry.fromMonth,
      fromDay: entry.fromDay,
      toMonth: entry.toMonth,
      toDay: entry.toDay,
      holiday: entry.holiday,
      mixIn: entry.mixIn,
    ),
];

/// The season or holiday of [plan] airing on [day]: a take-over holiday
/// first, then the season (null when none covers the day).
SeasonEntry? seasonOn(SeasonalPlan plan, DateTime day) {
  final active = [
    for (final e in plan.entries)
      if (isInYearWindow(day.month, day.day, e.fromMonth, e.fromDay, e.toMonth, e.toDay)) e,
  ];
  return active.where((e) => e.holiday && !e.mixIn).firstOrNull ?? active.where((e) => !e.holiday).firstOrNull;
}
