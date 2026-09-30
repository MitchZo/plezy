import 'dart:math';

import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../models/plex/plex_restriction.dart';

class ShelfCandidate {
  const ShelfCandidate(this.item, {this.borrowed = false});

  final MediaItem item;
  final bool borrowed;
}

class Shelf {
  const Shelf(this.title, this.items);

  final String title;
  final List<MediaItem> items;
}

/// One Plex friend's highly rated titles, keyed by Plex Discover id (the
/// tail of a `plex://movie/<id>` or `plex://show/<id>` guid) so the rating
/// matches any copy of the title on any reachable server.
class FriendLikes {
  const FriendLikes({required this.name, required this.likedIds});

  final String name;
  final Set<String> likedIds;
}

/// The Plex Discover id behind [item]'s guid, or null for legacy-agent and
/// non-Plex items. Community ratings are keyed by this id.
String? plexDiscoverId(MediaItem item) {
  final guid = item.guid;
  if (guid == null || !guid.startsWith('plex://')) return null;
  return guid.substring(guid.lastIndexOf('/') + 1);
}

enum ShelfSort { shuffle, shuffleUnwatchedFirst, releaseDateDescending }

typedef MonthDay = ({int month, int day});

class ShelfRule {
  const ShelfRule({
    required this.title,
    this.dates,
    this.hours,
    required this.qualifies,
    this.collectionDefinesPool = false,
    required this.sort,
    required this.kinds,
    required this.drawsBorrowed,
  });

  final String Function(String profileName) title;
  final ({MonthDay first, MonthDay last})? dates;
  final ({int fromHour, int untilHour})? hours;
  final bool Function(MediaItem item, DateTime now) qualifies;
  final bool collectionDefinesPool;
  final ShelfSort sort;
  final Set<MediaKind> kinds;
  final bool drawsBorrowed;
}

const minShelfSize = 5;
const maxShuffledShelfSize = 24;

const _movies = {MediaKind.movie};
const _moviesAndShows = {MediaKind.movie, MediaKind.show};
const _audienceSources = {'audience', 'rottenTomatoesAudience'};

final List<ShelfRule> shelfRules = [
  _seasonal(
    'Spookies',
    first: (month: 9, day: 25),
    last: (month: 10, day: 31),
    genres: {'horror', 'thriller'},
    keywords: ['halloween'],
  ),
  _seasonal(
    'Christmas',
    first: (month: 11, day: 24),
    last: (month: 12, day: 26),
    genres: {'holiday'},
    keywords: ['christmas', 'santa', 'elf', 'holiday'],
  ),
  _seasonal(
    "Valentine's",
    first: (month: 2, day: 7),
    last: (month: 2, day: 14),
    genres: {'romance', 'romantic comedy'},
  ),
  _seasonal(
    'Summer Blockbusters',
    first: (month: 6, day: 1),
    last: (month: 8, day: 31),
    genres: {'action', 'adventure'},
    minAudienceRating: 7.0,
  ),
  ShelfRule(
    title: (_) => 'Family Movie Night',
    hours: (fromHour: 16, untilHour: 19),
    qualifies: (item, _) => PlexRestrictionLevel.olderKid.admitsTitle(
      contentRating: item.contentRating,
      year: item.year,
      genres: item.genres ?? const [],
    ),
    sort: ShelfSort.shuffleUnwatchedFirst,
    kinds: _moviesAndShows,
    drawsBorrowed: true,
  ),
  ShelfRule(
    title: (_) => 'Critically Acclaimed',
    qualifies: (item, _) => (item.rating ?? 0) >= 8.0 && _unwatched(item),
    sort: ShelfSort.shuffle,
    kinds: _moviesAndShows,
    drawsBorrowed: false,
  ),
  ShelfRule(
    title: (_) => 'New Releases',
    qualifies: _releasedWithinSixMonths,
    sort: ShelfSort.releaseDateDescending,
    kinds: _movies,
    drawsBorrowed: true,
  ),
  ShelfRule(
    title: (name) => '$name Liked',
    qualifies: (item, _) => (item.userRating ?? 0) >= 8,
    sort: ShelfSort.shuffle,
    kinds: _moviesAndShows,
    drawsBorrowed: false,
  ),
];

/// Friends' shelves follow the fixed rules, one `<Friend> Liked` per friend
/// in the order given. A friend's rating is their own, so their shelf draws
/// from borrowed servers too.
List<Shelf> composeShelves({
  required List<ShelfCandidate> catalogue,
  required String profileName,
  required DateTime now,
  required int seed,
  List<FriendLikes> friendLikes = const [],
}) {
  final canonical = [...catalogue]..sort((a, b) => a.item.globalKey.compareTo(b.item.globalKey));
  return [
    for (final rule in shelfRules)
      if (_inWindow(rule, now)) ?_compose(rule, canonical, rule.title(profileName), now, seed),
    for (final friend in friendLikes) ?_compose(_friendRule(friend), canonical, '${friend.name} Liked', now, seed),
  ];
}

ShelfRule _friendRule(FriendLikes friend) => ShelfRule(
  title: (_) => '${friend.name} Liked',
  qualifies: (item, _) => friend.likedIds.contains(plexDiscoverId(item)),
  sort: ShelfSort.shuffle,
  kinds: _moviesAndShows,
  drawsBorrowed: true,
);

Shelf? _compose(ShelfRule rule, List<ShelfCandidate> catalogue, String title, DateTime now, int seed) {
  final eligible = [
    for (final candidate in catalogue)
      if (rule.kinds.contains(candidate.item.kind) && (rule.drawsBorrowed || !candidate.borrowed)) candidate.item,
  ];
  final collected = rule.collectionDefinesPool
      ? eligible.where((item) => _inCollection(item, title)).toList()
      : const <MediaItem>[];
  final pool = collected.isNotEmpty ? collected : eligible.where((item) => rule.qualifies(item, now)).toList();
  final items = _order(rule.sort, pool, seed);
  return items.length < minShelfSize ? null : Shelf(title, items);
}

List<MediaItem> _order(ShelfSort sort, List<MediaItem> pool, int seed) {
  switch (sort) {
    case ShelfSort.releaseDateDescending:
      final dated = [for (final item in pool) (item: item, released: _releaseDate(item) ?? DateTime(0))];
      dated.sort((a, b) => b.released.compareTo(a.released));
      return [for (final entry in dated) entry.item];
    case ShelfSort.shuffle:
      return (pool..shuffle(Random(seed))).take(maxShuffledShelfSize).toList();
    case ShelfSort.shuffleUnwatchedFirst:
      pool.shuffle(Random(seed));
      return [
        ...pool.where(_unwatched),
        ...pool.where((item) => !_unwatched(item)),
      ].take(maxShuffledShelfSize).toList();
  }
}

ShelfRule _seasonal(
  String title, {
  required MonthDay first,
  required MonthDay last,
  required Set<String> genres,
  List<String> keywords = const [],
  double? minAudienceRating,
}) {
  final keywordPattern = keywords.isEmpty ? null : RegExp('\\b(${keywords.join('|')})', caseSensitive: false);
  return ShelfRule(
    title: (_) => title,
    dates: (first: first, last: last),
    qualifies: (item, _) {
      final matches =
          (item.genres ?? const []).any((genre) => genres.contains(genre.trim().toLowerCase())) ||
          (keywordPattern?.hasMatch(item.title ?? '') ?? false);
      return matches && (minAudienceRating == null || (_audienceRating(item) ?? 0) >= minAudienceRating);
    },
    collectionDefinesPool: true,
    sort: ShelfSort.shuffle,
    kinds: _moviesAndShows,
    drawsBorrowed: true,
  );
}

bool _inWindow(ShelfRule rule, DateTime now) {
  final dates = rule.dates;
  final hours = rule.hours;
  final today = _monthDayKey((month: now.month, day: now.day));
  final inDates = dates == null || (today >= _monthDayKey(dates.first) && today <= _monthDayKey(dates.last));
  final inHours = hours == null || (now.hour >= hours.fromHour && now.hour < hours.untilHour);
  return inDates && inHours;
}

int _monthDayKey(MonthDay date) => date.month * 100 + date.day;

bool _inCollection(MediaItem item, String title) {
  final wanted = title.toLowerCase();
  return (item.collections ?? const []).any((name) => name.trim().toLowerCase() == wanted);
}

bool _unwatched(MediaItem item) => switch (item.kind) {
  MediaKind.show => (item.viewedLeafCount ?? 0) == 0,
  _ => (item.viewCount ?? 0) == 0,
};

double? _audienceRating(MediaItem item) {
  for (final source in item.ratings ?? const []) {
    if (_audienceSources.contains(source.source)) return source.value;
  }
  return null;
}

DateTime? _releaseDate(MediaItem item) {
  final raw = item.originallyAvailableAt;
  return raw == null ? null : DateTime.tryParse(raw);
}

bool _releasedWithinSixMonths(MediaItem item, DateTime now) {
  final released = _releaseDate(item);
  if (released == null) return false;
  final today = DateTime(now.year, now.month, now.day);
  final cutoff = DateTime(now.year, now.month - 6, now.day);
  return !released.isBefore(cutoff) && !released.isAfter(today);
}
