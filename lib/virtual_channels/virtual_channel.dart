/// Data model for virtual channels: user-built "TV channels" that play items
/// from the user's own libraries on a schedule.
///
/// Everything here is plain Dart with hand-written JSON so the feature needs
/// no code generation and stays easy to merge with upstream Plezy.
library;

import '../media/media_item.dart';
import 'commercial_breaks.dart' as commercial;

// ---------------------------------------------------------------------------
// Rules
// ---------------------------------------------------------------------------

/// Selects movies by their metadata. Every set field must match (AND);
/// values inside [genres] are alternatives (OR).
class MovieRule {
  const MovieRule({
    this.genres = const [],
    this.yearFrom,
    this.yearTo,
    this.decades = const [],
    this.minRating,
    this.maxDurationMinutes,
    this.unwatchedOnly = false,
    this.excludedContentRatings = const [],
    this.serverIds = const [],
  });

  /// The rule for movies from any of [decades] (first years, e.g. 1980);
  /// none = any year. [yearFrom] and [yearTo] span them all, and [decades]
  /// is kept only when some decade in between is left out, so builds that
  /// predate it still read an unbroken run exactly.
  factory MovieRule.ofDecades(Set<int> decades) {
    final sorted = decades.toList()..sort();
    final unbroken = sorted.isEmpty || sorted.last - sorted.first == (sorted.length - 1) * 10;
    return MovieRule(
      yearFrom: sorted.firstOrNull,
      yearTo: sorted.isEmpty ? null : sorted.last + 9,
      decades: unbroken ? const [] : sorted,
    );
  }

  /// Genre names, matched case-insensitively. Empty = any genre.
  final List<String> genres;

  /// Inclusive release-year bounds.
  final int? yearFrom;
  final int? yearTo;

  /// Decades (first years) allowed inside the year bounds. Empty = all of
  /// them.
  final List<int> decades;

  /// The decades this rule draws from, in order: [decades], or every decade
  /// of a year range that covers whole ones. Empty for any year, and for a
  /// range that cuts through a decade.
  List<int> get chosenDecades {
    if (decades.isNotEmpty) return decades.toList()..sort();
    final from = yearFrom, to = yearTo;
    if (from == null || to == null || from % 10 != 0 || to % 10 != 9) return const [];
    return [for (var d = from; d < to; d += 10) d];
  }

  /// Minimum rating on the server's 0–10 scale.
  final double? minRating;

  /// Longest runtime allowed, in minutes.
  final int? maxDurationMinutes;

  final bool unwatchedOnly;

  /// Content ratings to leave out (e.g. `NC-17`), matched case-insensitively.
  final List<String> excludedContentRatings;

  /// Servers to draw from. Empty = every connected server.
  final List<String> serverIds;

  /// Whether [item] satisfies every client-side condition of this rule.
  ///
  /// Genre is checked only when the item carries genres: list responses do
  /// not always include them, and the resolver already asks the server to
  /// filter by genre.
  bool matches(MediaItem item) {
    final year = item.year;
    if (!_inYearRange(year, yearFrom, yearTo)) return false;
    if (decades.isNotEmpty && (year == null || !decades.contains(year - year % 10))) return false;
    if (minRating != null) {
      final rating = item.rating;
      if (rating == null || rating < minRating!) return false;
    }
    if (maxDurationMinutes != null) {
      final ms = item.durationMs;
      if (ms == null || ms > maxDurationMinutes! * 60000) return false;
    }
    if (unwatchedOnly && (item.viewCount ?? 0) > 0) return false;
    if (_hasExcludedRating(item, excludedContentRatings)) return false;
    return _matchesAnyName(item.genres, genres);
  }

  Map<String, Object?> toJson() => {
    if (genres.isNotEmpty) 'genres': genres,
    if (yearFrom != null) 'yearFrom': yearFrom,
    if (yearTo != null) 'yearTo': yearTo,
    if (decades.isNotEmpty) 'decades': decades,
    if (minRating != null) 'minRating': minRating,
    if (maxDurationMinutes != null) 'maxDurationMinutes': maxDurationMinutes,
    if (unwatchedOnly) 'unwatchedOnly': true,
    if (excludedContentRatings.isNotEmpty) 'excludedContentRatings': excludedContentRatings,
    if (serverIds.isNotEmpty) 'serverIds': serverIds,
  };

  factory MovieRule.fromJson(Map<String, Object?> json) => MovieRule(
    genres: _stringList(json['genres']),
    yearFrom: _int(json['yearFrom']),
    yearTo: _int(json['yearTo']),
    decades: [
      if (json['decades'] case final List<Object?> list)
        for (final d in list)
          if (d is num) d.toInt(),
    ],
    minRating: (json['minRating'] as num?)?.toDouble(),
    maxDurationMinutes: _int(json['maxDurationMinutes']),
    unwatchedOnly: json['unwatchedOnly'] == true,
    excludedContentRatings: _stringList(json['excludedContentRatings']),
    serverIds: _stringList(json['serverIds']),
  );
}

/// Selects whole shows by their metadata ("a type of show"), e.g. every show
/// in the Animation genre, or every show with the label `Saturday cartoons`.
class ShowRule {
  const ShowRule({
    this.genres = const [],
    this.tags = const [],
    this.excludedTags = const [],
    this.yearFrom,
    this.yearTo,
    this.excludedContentRatings = const [],
    this.excludedShowIds = const [],
    this.serverIds = const [],
  });

  /// Genre names (OR). Empty = any genre.
  final List<String> genres;

  /// Plex labels / Jellyfin tags (OR). Empty = any.
  final List<String> tags;

  /// Shows carrying any of these labels or tags are left out.
  final List<String> excludedTags;

  /// Inclusive bounds on the show's first-aired year.
  final int? yearFrom;
  final int? yearTo;

  final List<String> excludedContentRatings;

  /// Global keys (`serverId:showId`) of shows to leave out.
  final List<String> excludedShowIds;

  /// Servers to draw from. Empty = every connected server.
  final List<String> serverIds;

  /// Whether the show [show] passes the client-side conditions.
  bool matches(MediaItem show) {
    if (!_inYearRange(show.year, yearFrom, yearTo)) return false;
    if (_hasExcludedRating(show, excludedContentRatings)) return false;
    if (excludedShowIds.contains(show.globalKey)) return false;
    final showTags = show.labels;
    if (excludedTags.isNotEmpty && showTags != null) {
      final excluded = excludedTags.map((t) => t.toLowerCase()).toSet();
      if (showTags.any((t) => excluded.contains(t.toLowerCase()))) return false;
    }
    return _matchesAnyName(show.genres, genres) && _matchesAnyName(showTags, tags);
  }

  Map<String, Object?> toJson() => {
    if (genres.isNotEmpty) 'genres': genres,
    if (tags.isNotEmpty) 'tags': tags,
    if (excludedTags.isNotEmpty) 'excludedTags': excludedTags,
    if (yearFrom != null) 'yearFrom': yearFrom,
    if (yearTo != null) 'yearTo': yearTo,
    if (excludedContentRatings.isNotEmpty) 'excludedContentRatings': excludedContentRatings,
    if (excludedShowIds.isNotEmpty) 'excludedShowIds': excludedShowIds,
    if (serverIds.isNotEmpty) 'serverIds': serverIds,
  };

  factory ShowRule.fromJson(Map<String, Object?> json) => ShowRule(
    genres: _stringList(json['genres']),
    tags: _stringList(json['tags']),
    excludedTags: _stringList(json['excludedTags']),
    yearFrom: _int(json['yearFrom']),
    yearTo: _int(json['yearTo']),
    excludedContentRatings: _stringList(json['excludedContentRatings']),
    excludedShowIds: _stringList(json['excludedShowIds']),
    serverIds: _stringList(json['serverIds']),
  );
}

/// Which episodes of a show may air. Applies to one [ShowSource], or to every
/// show a [ShowRuleSource] finds.
class EpisodeFilter {
  const EpisodeFilter({
    this.seasonFrom,
    this.seasonTo,
    this.excludedSeasons = const [],
    this.excludedEpisodeIds = const [],
    this.includeSpecials = false,
  });

  /// Inclusive season bounds. Null = no bound.
  final int? seasonFrom;
  final int? seasonTo;

  final List<int> excludedSeasons;

  /// Backend ids of single episodes to leave out.
  final List<String> excludedEpisodeIds;

  /// Whether season 0 ("Specials") may air.
  final bool includeSpecials;

  /// Whether every episode may air.
  bool get isEmpty =>
      seasonFrom == null &&
      seasonTo == null &&
      excludedSeasons.isEmpty &&
      excludedEpisodeIds.isEmpty &&
      !includeSpecials;

  /// Whether [season] is inside the season range (specials are always).
  bool inRange(int season) =>
      season == 0 || ((seasonFrom == null || season >= seasonFrom!) && (seasonTo == null || season <= seasonTo!));

  bool allows(MediaItem episode) {
    final season = episode.parentIndex;
    if (season == 0 && !includeSpecials) return false;
    if (season != null) {
      if (seasonFrom != null && season < seasonFrom!) return false;
      if (seasonTo != null && season > seasonTo!) return false;
      if (excludedSeasons.contains(season)) return false;
    }
    return !excludedEpisodeIds.contains(episode.id);
  }

  Map<String, Object?> toJson() => {
    if (seasonFrom != null) 'seasonFrom': seasonFrom,
    if (seasonTo != null) 'seasonTo': seasonTo,
    if (excludedSeasons.isNotEmpty) 'excludedSeasons': excludedSeasons,
    if (excludedEpisodeIds.isNotEmpty) 'excludedEpisodeIds': excludedEpisodeIds,
    if (includeSpecials) 'includeSpecials': true,
  };

  factory EpisodeFilter.fromJson(Map<String, Object?> json) => EpisodeFilter(
    seasonFrom: _int(json['seasonFrom']),
    seasonTo: _int(json['seasonTo']),
    excludedSeasons: _intList(json['excludedSeasons']),
    excludedEpisodeIds: _stringList(json['excludedEpisodeIds']),
    includeSpecials: json['includeSpecials'] == true,
  );
}

// ---------------------------------------------------------------------------
// Sources and pools
// ---------------------------------------------------------------------------

/// One collection or playlist on one server.
class CollectionSource {
  const CollectionSource({required this.serverId, required this.itemId, required this.title, this.isPlaylist = false});

  final String serverId;

  /// The collection's or playlist's backend id.
  final String itemId;

  /// Shown in the UI.
  final String title;

  /// True for a playlist, false for a collection.
  final bool isPlaylist;

  Map<String, Object?> toJson() => {
    'serverId': serverId,
    'itemId': itemId,
    'title': title,
    if (isPlaylist) 'isPlaylist': true,
  };

  factory CollectionSource.fromJson(Map<String, Object?> json) => CollectionSource(
    serverId: json['serverId'] as String? ?? '',
    itemId: json['itemId'] as String? ?? '',
    title: json['title'] as String? ?? '',
    isPlaylist: json['isPlaylist'] == true,
  );
}

/// Something a lineup draws items from. A [ContentPool] mixes any number.
sealed class PoolSource {
  const PoolSource();

  Map<String, Object?> toJson();

  static PoolSource? fromJson(Map<String, Object?> json) => switch (json['type']) {
    'movies' => MovieRuleSource(MovieRule.fromJson(_map(json['rule']))),
    'movie' => MovieSource(
      serverId: json['serverId'] as String? ?? '',
      movieId: json['movieId'] as String? ?? '',
      title: json['title'] as String? ?? '',
    ),
    'show' => ShowSource(
      serverId: json['serverId'] as String? ?? '',
      showId: json['showId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      episodes: EpisodeFilter.fromJson(_map(json['episodes'])),
    ),
    'showRule' => ShowRuleSource(
      ShowRule.fromJson(_map(json['rule'])),
      episodes: EpisodeFilter.fromJson(_map(json['episodes'])),
    ),
    'collection' => CollectionPoolSource(CollectionSource.fromJson(_map(json['collection']))),
    _ => null,
  };
}

/// One movie, picked by hand.
class MovieSource extends PoolSource {
  const MovieSource({required this.serverId, required this.movieId, required this.title});

  final String serverId;
  final String movieId;
  final String title;

  @override
  Map<String, Object?> toJson() => {'type': 'movie', 'serverId': serverId, 'movieId': movieId, 'title': title};
}

/// Movies matching a [MovieRule].
class MovieRuleSource extends PoolSource {
  const MovieRuleSource(this.rule);

  final MovieRule rule;

  @override
  Map<String, Object?> toJson() => {'type': 'movies', 'rule': rule.toJson()};
}

/// The episodes of one show.
class ShowSource extends PoolSource {
  const ShowSource({
    required this.serverId,
    required this.showId,
    required this.title,
    this.episodes = const EpisodeFilter(),
  });

  final String serverId;
  final String showId;
  final String title;
  final EpisodeFilter episodes;

  /// This show with [episodes] in place of its episode filter.
  ShowSource withEpisodes(EpisodeFilter episodes) =>
      ShowSource(serverId: serverId, showId: showId, title: title, episodes: episodes);

  @override
  Map<String, Object?> toJson() => {
    'type': 'show',
    'serverId': serverId,
    'showId': showId,
    'title': title,
    'episodes': episodes.toJson(),
  };
}

/// The episodes of every show matching a [ShowRule].
class ShowRuleSource extends PoolSource {
  const ShowRuleSource(this.rule, {this.episodes = const EpisodeFilter()});

  final ShowRule rule;
  final EpisodeFilter episodes;

  @override
  Map<String, Object?> toJson() => {'type': 'showRule', 'rule': rule.toJson(), 'episodes': episodes.toJson()};
}

/// The items of a collection or playlist.
class CollectionPoolSource extends PoolSource {
  const CollectionPoolSource(this.collection);

  final CollectionSource collection;

  @override
  Map<String, Object?> toJson() => {'type': 'collection', 'collection': collection.toJson()};
}

/// How a pool's items follow one another. Whatever the order, every item
/// airs once before any item airs again.
enum PoolOrder {
  /// A new random order every cycle.
  shuffle('shuffle'),

  /// Each show's episodes in season and episode order, one show after
  /// another (sources in the order listed); movies and collection items in
  /// source order. A single show loops from its first allowed episode.
  inOrder('inOrder'),

  /// Like [inOrder], but the shows take turns: one episode of each show, then
  /// the next episode of each, and so on.
  alternateShows('alternateShows'),

  /// Everything by first release, oldest first (episodes by air date).
  releaseDate('releaseDate');

  const PoolOrder(this.id);

  /// Persisted form; never rename.
  final String id;

  static PoolOrder fromId(String? id) => values.firstWhere((v) => v.id == id, orElse: () => shuffle);
}

/// What a lineup or a time slot draws from.
class ContentPool {
  const ContentPool({
    this.sources = const [],
    this.order = PoolOrder.shuffle,
    this.leftOut = const [],
    this.leftOutShows = const [],
  });

  final List<PoolSource> sources;
  final PoolOrder order;

  /// Movies and episodes taken off the channel by hand, whatever source
  /// brings them in, by their leave-out key (see `leaveOutKey`).
  final List<String> leftOut;

  /// Whole shows taken off the channel, by show key (see `showKeyOf`).
  final List<String> leftOutShows;

  bool get isEmpty => sources.isEmpty;

  ContentPool copyWith({
    List<PoolSource>? sources,
    PoolOrder? order,
    List<String>? leftOut,
    List<String>? leftOutShows,
  }) => ContentPool(
    sources: sources ?? this.sources,
    order: order ?? this.order,
    leftOut: leftOut ?? this.leftOut,
    leftOutShows: leftOutShows ?? this.leftOutShows,
  );

  Map<String, Object?> toJson() => {
    'sources': [for (final s in sources) s.toJson()],
    'order': order.id,
    if (leftOut.isNotEmpty) 'leftOut': leftOut,
    if (leftOutShows.isNotEmpty) 'leftOutShows': leftOutShows,
  };

  factory ContentPool.fromJson(Map<String, Object?> json) {
    final raw = json['sources'];
    List<String> strings(Object? value) => [
      if (value is List)
        for (final v in value)
          if (v is String) v,
    ];
    return ContentPool(
      sources: [
        if (raw is List)
          for (final s in raw)
            ?PoolSource.fromJson(_map(s)),
      ],
      order: PoolOrder.fromId(json['order'] as String?),
      leftOut: strings(json['leftOut']),
      leftOutShows: strings(json['leftOutShows']),
    );
  }
}

// ---------------------------------------------------------------------------
// Blocks
// ---------------------------------------------------------------------------

/// When a block airs: on chosen weekdays, or once on a date.
class Recurrence {
  const Recurrence.weekly({required this.weekdays, required this.startMinute}) : date = null;

  const Recurrence.once({required DateTime this.date, required this.startMinute}) : weekdays = const [];

  const Recurrence._(this.weekdays, this.date, this.startMinute);

  /// [DateTime.monday] … [DateTime.sunday]. Empty for a one-off block.
  final List<int> weekdays;

  /// The calendar day of a one-off block; only year, month and day are used.
  final DateTime? date;

  /// Minutes after local midnight, 0–1439.
  final int startMinute;

  bool get isOnce => date != null;

  Map<String, Object?> toJson() => {
    if (date != null) 'date': '${date!.year.toString().padLeft(4, '0')}-${_two(date!.month)}-${_two(date!.day)}',
    if (date == null) 'weekdays': weekdays,
    'startMinute': startMinute,
  };

  factory Recurrence.fromJson(Map<String, Object?> json) {
    final rawDate = json['date'] as String?;
    final parsed = rawDate == null ? null : DateTime.tryParse(rawDate);
    final rawDays = json['weekdays'];
    return Recurrence._(
      [
        if (rawDays is List)
          for (final d in rawDays)
            if (_int(d) case final day? when day >= DateTime.monday && day <= DateTime.sunday) day,
      ],
      parsed == null ? null : DateTime(parsed.year, parsed.month, parsed.day),
      _clampMinute(_int(json['startMinute']) ?? 0),
    );
  }
}

/// Order of the movies inside a marathon.
enum MarathonOrder {
  /// Oldest release first (falls back to year, then the server's order).
  releaseDate('releaseDate'),

  /// The order the server returns the collection's children.
  collection('collection');

  const MarathonOrder(this.id);

  final String id;

  static MarathonOrder fromId(String? id) => values.firstWhere((v) => v.id == id, orElse: () => releaseDate);
}

/// Something that interrupts a channel's normal lineup at set times.
sealed class ChannelBlock {
  const ChannelBlock({required this.id, required this.title, required this.recurrence});

  final String id;
  final String title;
  final Recurrence recurrence;

  Map<String, Object?> toJson();

  static ChannelBlock? fromJson(Map<String, Object?> json) => switch (json['type']) {
    'marathon' => MarathonBlock(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      recurrence: Recurrence.fromJson(_map(json['recurrence'])),
      source: CollectionSource.fromJson(_map(json['source'])),
      order: MarathonOrder.fromId(json['order'] as String?),
      fromIndex: _int(json['fromIndex']) ?? 1,
      toIndex: _int(json['toIndex']),
    ),
    'timeSlot' => TimeSlotBlock(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      recurrence: Recurrence.fromJson(_map(json['recurrence'])),
      pool: ContentPool.fromJson(_map(json['pool'])),
      lengthMinutes: _int(json['lengthMinutes']) ?? 60,
    ),
    _ => null,
  };
}

/// A collection played start to finish, in order, every time it airs.
class MarathonBlock extends ChannelBlock {
  const MarathonBlock({
    required super.id,
    required super.title,
    required super.recurrence,
    required this.source,
    this.order = MarathonOrder.releaseDate,
    this.fromIndex = 1,
    this.toIndex,
  });

  final CollectionSource source;
  final MarathonOrder order;

  /// First movie, 1-based, after ordering.
  final int fromIndex;

  /// Last movie, 1-based and inclusive. Null = through the end.
  final int? toIndex;

  @override
  Map<String, Object?> toJson() => {
    'type': 'marathon',
    'id': id,
    'title': title,
    'recurrence': recurrence.toJson(),
    'source': source.toJson(),
    'order': order.id,
    'fromIndex': fromIndex,
    if (toIndex != null) 'toIndex': toIndex,
  };
}

/// A fixed window filled from a pool, e.g. Saturday-morning cartoons from
/// 6:00 to 10:00. Each airing continues the pool's rotation where the last
/// one stopped, and the last episode plays to its end even past the window.
class TimeSlotBlock extends ChannelBlock {
  const TimeSlotBlock({
    required super.id,
    required super.title,
    required super.recurrence,
    required this.pool,
    required this.lengthMinutes,
  });

  final ContentPool pool;

  /// Length of the window, in minutes.
  final int lengthMinutes;

  Duration get length => Duration(minutes: lengthMinutes);

  @override
  Map<String, Object?> toJson() => {
    'type': 'timeSlot',
    'id': id,
    'title': title,
    'recurrence': recurrence.toJson(),
    'pool': pool.toJson(),
    'lengthMinutes': lengthMinutes,
  };
}

// ---------------------------------------------------------------------------
// Channel
// ---------------------------------------------------------------------------

/// A user-built channel.
/// What a channel is built around, chosen first in the editor; it decides
/// which settings the editor offers.
enum ChannelKind {
  /// One show, a season range of it, on a loop.
  oneShow('oneShow'),

  /// Picked shows, shows by genre or tag, collections.
  shows('shows'),

  /// Movies matching genre, decade and other filters, plus any picks.
  movieFilters('movieFilters'),

  /// Only the movies and collections listed.
  pickedMovies('pickedMovies'),

  /// Movies and episodes that change with the calendar.
  seasonal('seasonal');

  const ChannelKind(this.id);

  /// Persisted form; never rename.
  final String id;

  static ChannelKind? fromId(Object? id) => values.where((v) => v.id == id).firstOrNull;
}

/// When a channel's programs may start. On a grid, a program that ends
/// between marks is followed by a break until the next mark; programs are
/// never cut short to make a mark.
enum ProgramStarts {
  /// Back to back, whenever the previous one ends (the default).
  continuous('continuous', null),

  /// On the hour and half hour (:00 and :30).
  halfHour('halfHour', 30),

  /// On the hour (:00).
  hourly('hourly', 60);

  const ProgramStarts(this.id, this.gridMinutes);

  /// Persisted form; never rename.
  final String id;

  /// Minutes between start marks; null when programs run back to back.
  final int? gridMinutes;

  static ProgramStarts fromId(Object? id) => values.firstWhere((v) => v.id == id, orElse: () => continuous);
}

/// Where the clips that fill a grid channel's breaks come from.
sealed class BreakClipSource {
  const BreakClipSource();

  /// Saved as the channel's `breakFiller` (a Plex collection, the original
  /// form) or `breakClips: "archive"`.
  static BreakClipSource? fromChannelJson(Map<String, Object?> json) {
    if (json['breakClips'] == 'archive') {
      final categories = json['breakClipCategories'];
      return ArchiveBreakClips(
        match: ArchiveClipMatch.fromId(json['breakClipMatch']),
        categories: [
          if (categories is List)
            for (final c in categories)
              if (c is String) c,
        ],
      );
    }
    final plex = json['breakFiller'];
    return plex is Map ? PlexBreakClips(CollectionSource.fromJson(plex.cast<String, Object?>())) : null;
  }

  Map<String, Object?> toChannelJson() => switch (this) {
    PlexBreakClips(:final collection) => {'breakFiller': collection.toJson()},
    ArchiveBreakClips(:final match, :final categories) => {
      'breakClips': 'archive',
      if (match != ArchiveClipMatch.channel) 'breakClipMatch': match.id,
      if (match == ArchiveClipMatch.categories) 'breakClipCategories': categories,
    },
  };
}

/// Which Internet Archive clips a channel airs in its breaks.
enum ArchiveClipMatch {
  /// Clips that suit the channel: its era and its audience (the default).
  channel('channel'),

  /// Any clip.
  any('any'),

  /// Clips of the categories the viewer picked.
  categories('categories');

  const ArchiveClipMatch(this.id);

  /// Persisted form; never rename.
  final String id;

  static ArchiveClipMatch fromId(Object? id) => values.firstWhere((v) => v.id == id, orElse: () => channel);
}

/// A collection's clips (commercials, trailers, shorts) on a media server.
final class PlexBreakClips extends BreakClipSource {
  const PlexBreakClips(this.collection);

  final CollectionSource collection;
}

/// Vintage commercials from the Internet Archive, streamed through the
/// channel's break service; no media server needed.
final class ArchiveBreakClips extends BreakClipSource {
  const ArchiveBreakClips({this.match = ArchiveClipMatch.channel, this.categories = const []});

  /// Which of the service's clips this channel airs.
  final ArchiveClipMatch match;

  /// The categories picked, when [match] is [ArchiveClipMatch.categories].
  final List<String> categories;
}

/// One season or holiday of a seasonal channel, every year from
/// [fromMonth]/[fromDay] through [toMonth]/[toDay]. Its movies and episodes
/// are those with one of its [tags] or [genres], or whose title or
/// description mentions one of its [words], plus whatever its [sources] list
/// (collections, picked movies); [excluded] (item keys) are left out.
class SeasonEntry {
  const SeasonEntry({
    required this.id,
    required this.name,
    required this.fromMonth,
    required this.fromDay,
    required this.toMonth,
    required this.toDay,
    this.holiday = false,
    this.mixIn = false,
    this.tags = const [],
    this.genres = const [],
    this.words = const [],
    this.sources = const [],
    this.excluded = const [],
    this.excludedShows = const [],
    this.excludedContentRatings = const [],
  });

  final String id;
  final String name;
  final int fromMonth;
  final int fromDay;
  final int toMonth;
  final int toDay;

  /// A holiday sits on top of a season on its dates.
  final bool holiday;

  /// A holiday that takes turns with its season instead of taking over.
  final bool mixIn;
  final List<String> tags;
  final List<String> genres;
  final List<String> words;
  final List<PoolSource> sources;

  /// Movies and episodes left out, by item key.
  final List<String> excluded;

  /// Shows left out whole, by [showKeyOf]: none of their episodes plays,
  /// including ones found later.
  final List<String> excludedShows;
  final List<String> excludedContentRatings;

  SeasonEntry copyWith({
    String? name,
    int? fromMonth,
    int? fromDay,
    int? toMonth,
    int? toDay,
    bool? mixIn,
    List<String>? tags,
    List<String>? genres,
    List<String>? words,
    List<PoolSource>? sources,
    List<String>? excluded,
    List<String>? excludedShows,
    List<String>? excludedContentRatings,
  }) => SeasonEntry(
    id: id,
    name: name ?? this.name,
    fromMonth: fromMonth ?? this.fromMonth,
    fromDay: fromDay ?? this.fromDay,
    toMonth: toMonth ?? this.toMonth,
    toDay: toDay ?? this.toDay,
    holiday: holiday,
    mixIn: mixIn ?? this.mixIn,
    tags: tags ?? this.tags,
    genres: genres ?? this.genres,
    words: words ?? this.words,
    sources: sources ?? this.sources,
    excluded: excluded ?? this.excluded,
    excludedShows: excludedShows ?? this.excludedShows,
    excludedContentRatings: excludedContentRatings ?? this.excludedContentRatings,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'from': [fromMonth, fromDay],
    'to': [toMonth, toDay],
    if (holiday) 'holiday': true,
    if (mixIn) 'mixIn': true,
    if (tags.isNotEmpty) 'tags': tags,
    if (genres.isNotEmpty) 'genres': genres,
    if (words.isNotEmpty) 'words': words,
    if (sources.isNotEmpty) 'sources': [for (final s in sources) s.toJson()],
    if (excluded.isNotEmpty) 'excluded': excluded,
    if (excludedShows.isNotEmpty) 'excludedShows': excludedShows,
    if (excludedContentRatings.isNotEmpty) 'excludedContentRatings': excludedContentRatings,
  };

  static SeasonEntry? fromJson(Map<String, Object?> json) {
    final from = json['from'];
    final to = json['to'];
    if (from is! List || to is! List || from.length != 2 || to.length != 2) return null;
    final fromMonth = _int(from[0]);
    final fromDay = _int(from[1]);
    final toMonth = _int(to[0]);
    final toDay = _int(to[1]);
    if (fromMonth == null || fromDay == null || toMonth == null || toDay == null) return null;
    final rawSources = json['sources'];
    return SeasonEntry(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      fromMonth: fromMonth,
      fromDay: fromDay,
      toMonth: toMonth,
      toDay: toDay,
      holiday: json['holiday'] == true,
      mixIn: json['mixIn'] == true,
      tags: _stringList(json['tags']),
      genres: _stringList(json['genres']),
      words: _stringList(json['words']),
      sources: [
        if (rawSources is List)
          for (final s in rawSources) ?PoolSource.fromJson(_map(s)),
      ],
      excluded: _stringList(json['excluded']),
      excludedShows: _stringList(json['excludedShows']),
      excludedContentRatings: _stringList(json['excludedContentRatings']),
    );
  }
}

/// What a seasonal channel plays through the year.
class SeasonalPlan {
  const SeasonalPlan({this.entries = const [], this.movies = true, this.episodes = true, this.shows = const []});

  /// Seasons and holidays, in the order shown.
  final List<SeasonEntry> entries;

  /// Whether movies play.
  final bool movies;

  /// Whether episodes of shows play.
  final bool episodes;

  /// The shows episodes come from; empty for every show.
  final List<ShowSource> shows;

  SeasonalPlan copyWith({List<SeasonEntry>? entries, bool? movies, bool? episodes, List<ShowSource>? shows}) =>
      SeasonalPlan(
        entries: entries ?? this.entries,
        movies: movies ?? this.movies,
        episodes: episodes ?? this.episodes,
        shows: shows ?? this.shows,
      );

  Map<String, Object?> toJson() => {
    'entries': [for (final e in entries) e.toJson()],
    'movies': movies,
    'episodes': episodes,
    if (shows.isNotEmpty) 'shows': [for (final s in shows) s.toJson()],
  };

  factory SeasonalPlan.fromJson(Map<String, Object?> json) {
    final rawEntries = json['entries'];
    final rawShows = json['shows'];
    return SeasonalPlan(
      entries: [
        if (rawEntries is List)
          for (final e in rawEntries) ?SeasonEntry.fromJson(_map(e)),
      ],
      movies: json['movies'] != false,
      episodes: json['episodes'] != false,
      shows: [
        if (rawShows is List)
          for (final s in rawShows)
            if (PoolSource.fromJson(_map(s)) case final ShowSource show) show,
      ],
    );
  }
}

/// A show channel's holiday episodes (found by their titles and
/// descriptions): when [enabled], they mix in around their holiday; with
/// [saveForHoliday], they air only then. [excluded] (episode keys) and the
/// episodes of [excludedShows] (by [showKeyOf]) are not treated as holiday
/// episodes.
class HolidayEpisodes {
  const HolidayEpisodes({
    this.enabled = false,
    this.saveForHoliday = true,
    this.excluded = const [],
    this.excludedShows = const [],
  });

  final bool enabled;
  final bool saveForHoliday;
  final List<String> excluded;
  final List<String> excludedShows;

  HolidayEpisodes copyWith({
    bool? enabled,
    bool? saveForHoliday,
    List<String>? excluded,
    List<String>? excludedShows,
  }) => HolidayEpisodes(
    enabled: enabled ?? this.enabled,
    saveForHoliday: saveForHoliday ?? this.saveForHoliday,
    excluded: excluded ?? this.excluded,
    excludedShows: excludedShows ?? this.excludedShows,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'saveForHoliday': saveForHoliday,
    if (excluded.isNotEmpty) 'excluded': excluded,
    if (excludedShows.isNotEmpty) 'excludedShows': excludedShows,
  };

  factory HolidayEpisodes.fromJson(Map<String, Object?> json) => HolidayEpisodes(
    enabled: json['enabled'] == true,
    saveForHoliday: json['saveForHoliday'] != false,
    excluded: _stringList(json['excluded']),
    excludedShows: _stringList(json['excludedShows']),
  );
}

/// How a channel's bug is drawn.
enum BugStyle {
  /// In its own colours (the default).
  asIs('asIs'),

  /// Flat white and see-through, the way real channels show theirs.
  white('white');

  const BugStyle(this.id);
  final String id;

  static BugStyle fromId(Object? id) => values.firstWhere((s) => s.id == id, orElse: () => asIs);
}

/// Which corner of the picture a channel's bug sits in.
enum BugCorner {
  topRight('topRight'),
  topLeft('topLeft'),
  bottomRight('bottomRight'),
  bottomLeft('bottomLeft');

  const BugCorner(this.id);
  final String id;

  static BugCorner fromId(Object? id) => values.firstWhere((c) => c.id == id, orElse: () => topRight);
}

/// A channel's bug: a logo from the channel hub's bugs folder, shown in a
/// corner while the channel plays.
class ChannelBug {
  const ChannelBug({required this.file, this.style = BugStyle.asIs, this.corner = BugCorner.topRight});

  /// Its file name on the hub, e.g. `Trek.svg`.
  final String file;
  final BugStyle style;
  final BugCorner corner;

  /// The name to show: the file name without its extension.
  String get label {
    final dot = file.lastIndexOf('.');
    return dot > 0 ? file.substring(0, dot) : file;
  }

  ChannelBug copyWith({String? file, BugStyle? style, BugCorner? corner}) =>
      ChannelBug(file: file ?? this.file, style: style ?? this.style, corner: corner ?? this.corner);

  Map<String, Object?> toJson() => {'file': file, 'style': style.id, 'corner': corner.id};

  /// Null when [json] names no file.
  static ChannelBug? fromJson(Object? json) {
    if (json is! Map) return null;
    final file = json['file'];
    if (file is! String || file.isEmpty) return null;
    return ChannelBug(file: file, style: BugStyle.fromId(json['style']), corner: BugCorner.fromId(json['corner']));
  }

  @override
  bool operator ==(Object other) =>
      other is ChannelBug && other.file == file && other.style == style && other.corner == corner;

  @override
  int get hashCode => Object.hash(file, style, corner);
}

class VirtualChannel {
  const VirtualChannel({
    required this.id,
    required this.number,
    required this.name,
    required this.lineup,
    this.kind,
    this.countsTowardHistory = false,
    this.blocks = const [],
    this.seasonal,
    this.holidayEpisodes = const HolidayEpisodes(),
    this.bug,
    this.hiddenPrograms = const {},
    this.skippedAirings = const {},
    this.programStarts = ProgramStarts.continuous,
    this.breakClips,
    this.commercialBreaks = false,
    this.breakService,
  });

  /// The logo in a corner while it plays; null for Ztv's own.
  final ChannelBug? bug;

  /// When programs start as saved: back to back, or on a half-hour or hour
  /// grid with breaks between. Read [effectiveProgramStarts] to schedule.
  final ProgramStarts programStarts;

  /// When programs actually start. Movie channels always run back to back at
  /// each movie's own length, whatever an older save says.
  ProgramStarts get effectiveProgramStarts => offersBreaks(effectiveKind) ? programStarts : ProgramStarts.continuous;

  /// Whether channels of [kind] can start programs on a grid, with breaks.
  static bool offersBreaks(ChannelKind kind) => switch (kind) {
    ChannelKind.movieFilters || ChannelKind.pickedMovies => false,
    ChannelKind.oneShow || ChannelKind.shows || ChannelKind.seasonal => true,
  };

  /// Short clips (commercials, trailers, shorts) that fill the breaks of a
  /// channel on a grid; without them (or for what they leave over) a
  /// "Coming up" countdown fills the break.
  final BreakClipSource? breakClips;

  /// Opted in to commercial breaks inside episodes (where the break service
  /// detected them for certain), and to short programs sharing a half hour.
  /// Read [effectiveCommercialBreaks] to schedule.
  final bool commercialBreaks;

  /// The break service's address as typed (`http://host:3142`, or its
  /// `breaks.json`): break marks, and Internet Archive clips.
  final String? breakService;

  /// The break service's base URL, when one is set and valid.
  Uri? get breakServiceBase => commercial.breakServiceBase(breakService);

  /// Whether episodes air in parts around commercial breaks: opted in, on a
  /// grid, with a break service to say where.
  bool get effectiveCommercialBreaks =>
      commercialBreaks && effectiveProgramStarts != ProgramStarts.continuous && breakServiceBase != null;

  /// Stable item/show identity to display name, across every pool in this channel.
  final Map<String, String> hiddenPrograms;

  /// Airing identity to the instant the replacement should begin (epoch ms).
  final Map<String, int> skippedAirings;

  /// A seasonal channel's seasons and holidays.
  final SeasonalPlan? seasonal;

  /// A show channel's holiday episodes.
  final HolidayEpisodes holidayEpisodes;

  final String id;
  final int number;
  final String name;

  /// What the channel was built as; null for channels saved before kinds
  /// existed (see [effectiveKind]).
  final ChannelKind? kind;

  /// [kind], or for an older channel the kind its lineup fits best.
  ChannelKind get effectiveKind {
    final known = kind;
    if (known != null) return known;
    if (seasonal != null) return ChannelKind.seasonal;
    final sources = lineup.sources;
    if (sources.any((s) => s is MovieRuleSource)) return ChannelKind.movieFilters;
    if (sources.any((s) => s is MovieSource)) return ChannelKind.pickedMovies;
    final shows = sources.whereType<ShowSource>().length;
    if (shows == 1 && sources.length == 1) return ChannelKind.oneShow;
    if (shows == 0 && sources.isNotEmpty && sources.every((s) => s is CollectionPoolSource)) {
      return ChannelKind.pickedMovies;
    }
    return ChannelKind.shows;
  }

  /// What plays when no block is airing.
  final ContentPool lineup;

  /// Whether watching this channel reports progress and scrobbles. No longer
  /// offered: channels never report, and the credits prompt marks programs
  /// watched on request. Kept so older saved channels still load.
  final bool countsTowardHistory;

  final List<ChannelBlock> blocks;

  VirtualChannel copyWith({
    int? number,
    String? name,
    ContentPool? lineup,
    ChannelKind? kind,
    bool? countsTowardHistory,
    List<ChannelBlock>? blocks,
    SeasonalPlan? seasonal,
    HolidayEpisodes? holidayEpisodes,
    ChannelBug? bug,
    bool clearBug = false,
    Map<String, String>? hiddenPrograms,
    Map<String, int>? skippedAirings,
    ProgramStarts? programStarts,
    BreakClipSource? breakClips,
    bool clearBreakClips = false,
    bool? commercialBreaks,
    String? breakService,
  }) => VirtualChannel(
    id: id,
    hiddenPrograms: hiddenPrograms ?? this.hiddenPrograms,
    skippedAirings: skippedAirings ?? this.skippedAirings,
    number: number ?? this.number,
    name: name ?? this.name,
    lineup: lineup ?? this.lineup,
    kind: kind ?? this.kind,
    countsTowardHistory: countsTowardHistory ?? this.countsTowardHistory,
    blocks: blocks ?? this.blocks,
    seasonal: seasonal ?? this.seasonal,
    holidayEpisodes: holidayEpisodes ?? this.holidayEpisodes,
    bug: clearBug ? null : bug ?? this.bug,
    programStarts: programStarts ?? this.programStarts,
    breakClips: clearBreakClips ? null : breakClips ?? this.breakClips,
    commercialBreaks: commercialBreaks ?? this.commercialBreaks,
    breakService: breakService ?? this.breakService,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'number': number,
    'name': name,
    'lineup': lineup.toJson(),
    if (hiddenPrograms.isNotEmpty) 'hiddenPrograms': hiddenPrograms,
    if (skippedAirings.isNotEmpty) 'skippedAirings': skippedAirings,
    if (kind != null) 'kind': kind!.id,
    if (countsTowardHistory) 'countsTowardHistory': true,
    if (blocks.isNotEmpty) 'blocks': [for (final b in blocks) b.toJson()],
    if (seasonal != null) 'seasonal': seasonal!.toJson(),
    if (holidayEpisodes.enabled || holidayEpisodes.excluded.isNotEmpty) 'holidayEpisodes': holidayEpisodes.toJson(),
    if (bug != null) 'bug': bug!.toJson(),
    if (programStarts != ProgramStarts.continuous) 'programStarts': programStarts.id,
    ...?breakClips?.toChannelJson(),
    if (commercialBreaks) 'commercialBreaks': true,
    if (breakService case final service? when service.trim().isNotEmpty) 'breakService': service.trim(),
  };

  factory VirtualChannel.fromJson(Map<String, Object?> json) {
    final rawBlocks = json['blocks'];
    return VirtualChannel(
      id: json['id'] as String? ?? '',
      number: _int(json['number']) ?? 0,
      name: json['name'] as String? ?? '',
      hiddenPrograms: {
        for (final e in _map(json['hiddenPrograms']).entries)
          if (e.value is String) e.key: e.value as String,
      },
      skippedAirings: {
        for (final e in _map(json['skippedAirings']).entries)
          if (e.value is int) e.key: e.value as int,
      },
      lineup: ContentPool.fromJson(_map(json['lineup'])),
      kind: ChannelKind.fromId(json['kind']),
      seasonal: json['seasonal'] is Map ? SeasonalPlan.fromJson(_map(json['seasonal'])) : null,
      holidayEpisodes: json['holidayEpisodes'] is Map
          ? HolidayEpisodes.fromJson(_map(json['holidayEpisodes']))
          : const HolidayEpisodes(),
      countsTowardHistory: json['countsTowardHistory'] == true,
      bug: ChannelBug.fromJson(json['bug']),
      programStarts: ProgramStarts.fromId(json['programStarts']),
      breakClips: BreakClipSource.fromChannelJson(json),
      commercialBreaks: json['commercialBreaks'] == true,
      breakService: json['breakService'] is String ? json['breakService'] as String : null,
      blocks: [
        if (rawBlocks is List)
          for (final b in rawBlocks)
            ?ChannelBlock.fromJson(_map(b)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

bool _inYearRange(int? year, int? from, int? to) {
  if (from != null && (year == null || year < from)) return false;
  if (to != null && (year == null || year > to)) return false;
  return true;
}

bool _hasExcludedRating(MediaItem item, List<String> excluded) {
  if (excluded.isEmpty) return false;
  final rating = item.contentRating?.toLowerCase();
  return rating != null && excluded.any((r) => r.toLowerCase() == rating);
}

/// True when [wanted] is empty, when the item does not list [have] (the
/// server already filtered), or when they share a name.
bool _matchesAnyName(List<String>? have, List<String> wanted) {
  if (wanted.isEmpty || have == null || have.isEmpty) return true;
  final set = wanted.map((w) => w.toLowerCase()).toSet();
  return have.any((h) => set.contains(h.toLowerCase()));
}

String _two(int v) => v.toString().padLeft(2, '0');

int _clampMinute(int v) => v < 0 ? 0 : (v > 1439 ? 1439 : v);

int? _int(Object? v) => v is int ? v : (v is num ? v.toInt() : null);

List<int> _intList(Object? v) => [
  if (v is List)
    for (final e in v)
      ?_int(e),
];

List<String> _stringList(Object? v) => v is List ? v.whereType<String>().toList() : const [];

Map<String, Object?> _map(Object? v) => v is Map ? v.cast<String, Object?>() : const {};
