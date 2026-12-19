/// Seasons and holidays: the suggested ones, how a movie or episode is
/// matched to one, and how a channel's items are split into the lineups the
/// schedule switches between through the year.
library;

import '../i18n/strings.g.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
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
bool mentionsAny(MediaItem item, List<String> words) => firstMention(item, words) != null;

/// The first of [words] that [item]'s title or description mentions (see
/// [mentionsAny]), or null.
String? firstMention(MediaItem item, List<String> words) {
  if (words.isEmpty) return null;
  final text = '${item.title ?? ''}\n${item.summary ?? ''}'.toLowerCase();
  if (text.trim().isEmpty) return null;
  for (final word in words) {
    final w = word.trim().toLowerCase();
    if (w.isEmpty) continue;
    if (_wordPattern(w).hasMatch(text)) return word.trim();
  }
  return null;
}

RegExp _wordPattern(String lowerWord) => _patterns.putIfAbsent(
  lowerWord,
  () => RegExp('(^|[^\\p{L}\\p{N}])${RegExp.escape(lowerWord)}(?=\$|[^\\p{L}\\p{N}])', unicode: true),
);

/// Why [item] matches [entry], for the review: the tag, genre or word that
/// found it (whether or not it is left out), or null when none does.
({String kind, String term})? matchReason(SeasonEntry entry, MediaItem item) {
  final names = {
    for (final name in [...?item.labels, ...?item.genres]) name.toLowerCase(),
  };
  for (final tag in entry.tags) {
    if (names.contains(tag.toLowerCase())) return (kind: 'tag', term: tag);
  }
  for (final genre in entry.genres) {
    if (names.contains(genre.toLowerCase())) return (kind: 'genre', term: genre);
  }
  final word = firstMention(item, entry.words);
  return word == null ? null : (kind: 'word', term: word);
}

/// Why [item] is a holiday episode: the first suggested holiday that finds
/// it, by its [matchReason].
({String kind, String term})? holidayMatchReason(MediaItem item) {
  for (final holiday in suggestedHolidays()) {
    final reason = matchReason(holiday, item);
    if (reason != null) return reason;
  }
  return null;
}

/// A short piece of [item]'s description for the review: the part around
/// [word] when the description mentions it, else its start. Null when there
/// is no description.
String? matchSnippet(MediaItem item, {String? word, int around = 70}) {
  final summary = item.summary?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (summary == null || summary.isEmpty) return null;
  final w = word?.trim().toLowerCase();
  final lower = summary.toLowerCase();
  // Positions in the lower-cased text only carry over when its length is the same.
  final at = w == null || w.isEmpty || lower.length != summary.length
      ? -1
      : (_wordPattern(w).firstMatch(lower)?.end ?? -1) - w.length;
  if (at < 0) {
    if (summary.length <= around * 2) return summary;
    final cut = summary.lastIndexOf(' ', around * 2);
    return '${summary.substring(0, cut > around ? cut : around * 2).trimRight()}…';
  }
  var start = at - around;
  var end = at + w!.length + around;
  if (start <= 0) {
    start = 0;
  } else {
    final space = summary.indexOf(' ', start);
    start = space < 0 || space >= at ? start : space + 1;
  }
  if (end >= summary.length) {
    end = summary.length;
  } else {
    final space = summary.lastIndexOf(' ', end);
    end = space <= at + w.length ? end : space;
  }
  return '${start > 0 ? '…' : ''}${summary.substring(start, end).trim()}${end < summary.length ? '…' : ''}';
}

/// Identifies the show an episode belongs to, for leaving out a whole show:
/// its title, ignoring case and punctuation, so the same show on two servers
/// shares it. Null for anything that is not an episode.
String? showKeyOf(MediaItem item) {
  if (item.kind != MediaKind.episode) return null;
  final title = item.grandparentTitle
      ?.toLowerCase()
      .replaceAll(RegExp("['\u2019]"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
  return title == null || title.isEmpty ? null : title;
}

/// The key a channel leaves [item] out by, the same for its copy on any
/// server: a movie by title and year, an episode by show, season and number
/// (anything else by its own key).
String leaveOutKey(MediaItem item) {
  if (item.kind == MediaKind.movie) return 'movie:${sameTitleKey(item)}';
  final show = showKeyOf(item);
  final season = item.parentIndex;
  final episode = item.index;
  if (show != null && season != null && episode != null) return 'episode:$show|$season|$episode';
  return item.globalKey;
}

/// Whether [pool] has [item] taken off by hand, alone or with its show.
bool isTakenOff(ContentPool pool, MediaItem item) {
  if (pool.leftOut.isEmpty && pool.leftOutShows.isEmpty) return false;
  if (pool.leftOut.contains(leaveOutKey(item))) return true;
  final show = showKeyOf(item);
  return show != null && pool.leftOutShows.contains(show);
}

/// Whether [item] is left out: by its own key in [excluded], or, for an
/// episode, by its show in [excludedShows].
bool isLeftOut(MediaItem item, {required Iterable<String> excluded, required Iterable<String> excludedShows}) {
  if (excluded.contains(item.globalKey)) return true;
  if (excludedShows.isEmpty) return false;
  final show = showKeyOf(item);
  return show != null && excludedShows.contains(show);
}

String seasonalRating(String? value) {
  final rating = value?.trim().toUpperCase().split('/').last.trim() ?? '';
  return switch (rating) {
    '' || 'NOT RATED' || 'UNRATED' => 'NR',
    'TV-Y7-FV' => 'TV-Y7',
    _ => rating,
  };
}

/// Whether [item] belongs to [entry] by one of its tags or genres, or by a
/// word in its title or description. Items [entry] leaves out (or whose show
/// it leaves out) never do.
bool seasonMatches(SeasonEntry entry, MediaItem item) {
  if (isLeftOut(item, excluded: entry.excluded, excludedShows: entry.excludedShows)) return false;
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
      if ((listed.contains(item)
              ? !isLeftOut(item, excluded: entry.excluded, excludedShows: entry.excludedShows)
              : seasonMatches(entry, item)) &&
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
    if (item.grandparentTitle == null ||
        isLeftOut(item, excluded: settings.excluded, excludedShows: settings.excludedShows)) {
      continue;
    }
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
