/// Commercial breaks from a break service on the local network: where to cut
/// into an episode (its detected break marks) and, optionally, the clips to
/// air in the breaks (vintage commercials from the Internet Archive, cached
/// by the service).
///
/// The service answers, under one base URL:
/// - `GET breaks.json`: `{"episodes": {"12345": {"durationMs": n,
///   "breaksMs": [n, ...]}}}` (keyed by Plex ratingKey), marks where black (at least 1 s) overlaps
///   silence (at least 0.5 s), as detected by the service;
/// - `GET catalog.json`: `{"clips": [{"id", "title", "durationMs", "size"}]}`;
/// - `GET clips/{id}.mp4`: the clip (cached, or a redirect on a cache miss);
/// - `GET prefetch/{id}`: asks the service to cache a clip.
///
/// Everything here is pure: parsing and the rules for which marks are
/// trusted. Fetching lives in `break_service.dart`.
library;

import '../media/media_backend.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';

/// Programs shorter than this are never interrupted; on a channel with
/// commercial breaks they are grouped into half hours instead.
const shortProgram = Duration(minutes: 15);

/// Marks this close to the start or the end (a share of the running time)
/// are opening or closing credits, not breaks.
const _edgeShare = 0.12;

/// Marks closer together than this are one break.
const _minBreakGap = Duration(minutes: 2);

/// How far the service's duration may differ from the server's for the
/// marks to be trusted as being of the same file.
const _durationTolerance = Duration(seconds: 2);

/// Server id of Internet Archive clips: they come from the break service, not
/// from a media server.
const archiveServerId = 'ztv-archive';

/// The raw-field key holding an Archive clip's stream URL.
const _streamUrlKey = 'ztvStreamUrl';

/// The port the break service listens on, next to the Plex server.
const breakServicePort = 3142;

/// One episode's detected break marks, as the service reports them.
class EpisodeBreakMarks {
  const EpisodeBreakMarks({required this.durationMs, required this.breaksMs});

  final int durationMs;
  final List<int> breaksMs;
}

/// One clip of the service's Internet Archive catalog.
class ArchiveClip {
  const ArchiveClip({
    required this.id,
    required this.title,
    required this.durationMs,
    this.year,
    this.categories = const [],
  });

  final String id;
  final String title;
  final int durationMs;

  /// The year it aired, when the service knows or estimates it.
  final int? year;

  /// What it is, as the service tags it: `kids`, `christmas`, `video-games`...
  final List<String> categories;
}

/// The category of clips made for children's programming.
const kidsCategory = 'kids';

/// The category of clips that air only in December.
const christmasCategory = 'christmas';

/// A channel's Archive clips are widened past the best matches until there
/// are this many, so a narrow match does not repeat the same few clips.
const minMatchedClips = 16;

/// What a channel's own programs say about it, for matching clips to it.
class ChannelProfile {
  const ChannelProfile({this.decade, this.kids});

  /// Nothing known: every clip suits it equally.
  static const unknown = ChannelProfile();

  /// The decade most of its programs are from (1980, 1990...), if any have a year.
  final int? decade;

  /// Whether it is children's programming; null when its programs are unrated.
  final bool? kids;
}

const _kidsRatings = {'tv-y', 'tv-y7', 'tv-y7-fv', 'tv-g', 'g'};

/// The profile of a channel airing [programs]: its commonest decade, and
/// whether most of its rated programs carry a children's rating.
ChannelProfile channelProfile(Iterable<MediaItem> programs) {
  final decades = <int, int>{};
  var rated = 0;
  var kids = 0;
  for (final item in programs) {
    final year = item.year;
    if (year != null && year > 1900) decades.update(year ~/ 10 * 10, (n) => n + 1, ifAbsent: () => 1);
    final rating = item.contentRating?.trim().toLowerCase();
    if (rating != null && rating.isNotEmpty) {
      rated++;
      if (_kidsRatings.contains(rating)) kids++;
    }
  }
  int? decade;
  for (final MapEntry(:key, :value) in decades.entries) {
    // The earlier decade wins a tie, so the answer does not depend on order.
    if (decade == null || value > decades[decade]! || (value == decades[decade]! && key < decade)) decade = key;
  }
  return ChannelProfile(decade: decade, kids: rated == 0 ? null : kids * 2 > rated);
}

/// The Archive [clips] a channel airs. Christmas clips are held back outside
/// December unless the viewer picked that category.
///
/// - [categories] given: the clips in any of them (all the clips, when none is).
/// - [matchChannel]: the clips that suit [profile] best (the same decade
///   counts most, then the same audience), widened to the next best until
///   there are [minMatchedClips]. A preference, never a filter: with too few
///   good matches the rest still air.
/// - otherwise: every clip.
List<MediaItem> chooseArchiveClips(
  List<MediaItem> clips, {
  required bool matchChannel,
  List<String> categories = const [],
  ChannelProfile profile = ChannelProfile.unknown,
  required DateTime now,
}) {
  bool has(MediaItem clip, String category) => clip.genres?.contains(category) ?? false;
  if (categories.isNotEmpty) {
    final picked = [
      for (final clip in clips)
        if (categories.any((c) => has(clip, c))) clip,
    ];
    return picked.isEmpty ? clips : picked;
  }
  final december = now.month == DateTime.december;
  final inSeason = [
    for (final clip in clips)
      if (december || !has(clip, christmasCategory)) clip,
  ];
  if (!matchChannel) return inSeason;

  int score(MediaItem clip) {
    var points = 0;
    final year = clip.year;
    if (profile.decade != null && year != null && year ~/ 10 * 10 == profile.decade) points += 2;
    if (profile.kids != null && has(clip, kidsCategory) == profile.kids) points += 1;
    if (december && has(clip, christmasCategory)) points += 1;
    return points;
  }

  final byScore = <int, List<MediaItem>>{};
  for (final clip in inSeason) {
    byScore.putIfAbsent(score(clip), () => []).add(clip);
  }
  final result = <MediaItem>[];
  for (final points in byScore.keys.toList()..sort((a, b) => b.compareTo(a))) {
    if (result.length >= minMatchedClips) break;
    result.addAll(byScore[points]!);
  }
  return result;
}

/// The service's base URL from what the viewer typed: a base
/// (`http://host:3142`) or one of its files (`.../breaks.json`). Null unless
/// it is an http(s) URL with a host.
Uri? breakServiceBase(String? typed) {
  final text = typed?.trim() ?? '';
  if (text.isEmpty) return null;
  final uri = Uri.tryParse(text);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) return null;
  final segments = [...uri.pathSegments.where((s) => s.isNotEmpty)];
  if (segments.isNotEmpty && (segments.last == 'breaks.json' || segments.last == 'catalog.json')) {
    segments.removeLast();
  }
  return uri.replace(pathSegments: segments, query: null, fragment: null);
}

/// [base] with [path] below it.
Uri breakServiceUri(Uri base, List<String> path) =>
    base.replace(pathSegments: [...base.pathSegments.where((s) => s.isNotEmpty), ...path]);

/// The address to offer when the viewer turns breaks on: a build-time
/// default ([defined], from `--dart-define=ZTV_BREAK_FEED=...`), else the
/// break service's port on the first local Plex server's host. Null when
/// there is neither.
String? suggestedBreakServiceUrl({required String defined, required Iterable<String> plexHosts}) {
  if (defined.trim().isNotEmpty) return defined.trim();
  final host = plexHosts.firstOrNull;
  if (host == null) return null;
  return Uri(scheme: 'http', host: host, port: breakServicePort).toString();
}

/// The build-time default break service, if this build was given one.
const definedBreakService = String.fromEnvironment('ZTV_BREAK_FEED');

/// Parse `breaks.json`; anything malformed is left out.
Map<String, EpisodeBreakMarks> parseBreakFeed(Object? json) {
  final episodes = json is Map ? json['episodes'] : null;
  if (episodes is! Map) return const {};
  final result = <String, EpisodeBreakMarks>{};
  for (final MapEntry(:key, :value) in episodes.entries) {
    if (key is! String || value is! Map) continue;
    final duration = value['durationMs'];
    final breaks = value['breaksMs'];
    if (duration is! num || duration <= 0 || breaks is! List) continue;
    result[key] = EpisodeBreakMarks(
      durationMs: duration.toInt(),
      breaksMs: [
        for (final b in breaks)
          if (b is num && b > 0) b.toInt(),
      ],
    );
  }
  return result;
}

final _clipId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

/// Parse `catalog.json`; clips without a safe id or a length are left out.
List<ArchiveClip> parseArchiveCatalog(Object? json) {
  final clips = json is Map ? json['clips'] : null;
  if (clips is! List) return const [];
  final seen = <String>{};
  return [
    for (final c in clips)
      if (c is Map && c['id'] is String && _clipId.hasMatch(c['id'] as String))
        if (c['durationMs'] case final num duration when duration > 0)
          if (seen.add(c['id'] as String))
            ArchiveClip(
              id: c['id'] as String,
              title: c['title'] is String ? c['title'] as String : c['id'] as String,
              durationMs: duration.toInt(),
              year: c['year'] is num ? (c['year'] as num).toInt() : null,
              categories: [
                if (c['categories'] case final List<dynamic> categories)
                  for (final category in categories)
                    if (category is String) category,
              ],
            ),
  ];
}

/// Where to cut into [item] for breaks, from its [marks]: only a Plex
/// episode of at least [shortProgram] whose length matches the marks' (the
/// same file), and only marks clear of the opening and closing credits, at
/// least [_minBreakGap] apart. Empty when nothing is certain: the episode
/// then plays whole, with its break after it.
List<Duration> confidentBreaks(MediaItem item, EpisodeBreakMarks? marks) {
  if (marks == null || item.backend != MediaBackend.plex || item.kind != MediaKind.episode) return const [];
  final length = item.durationMs ?? 0;
  if (length < shortProgram.inMilliseconds) return const [];
  if ((length - marks.durationMs).abs() > _durationTolerance.inMilliseconds) return const [];
  final from = length * _edgeShare;
  final to = length * (1 - _edgeShare);
  final sorted = [
    for (final b in marks.breaksMs)
      if (b >= from && b <= to) b,
  ]..sort();
  final result = <Duration>[];
  for (final b in sorted) {
    if (result.isEmpty || b - result.last.inMilliseconds >= _minBreakGap.inMilliseconds) {
      result.add(Duration(milliseconds: b));
    }
  }
  return result;
}

/// A playable item for an Archive [clip], streamed from the service at [base].
MediaItem archiveClipItem(ArchiveClip clip, Uri base) => MediaItem(
  id: clip.id,
  backend: MediaBackend.plex,
  kind: MediaKind.clip,
  title: clip.title,
  durationMs: clip.durationMs,
  year: clip.year,
  genres: clip.categories.isEmpty ? null : clip.categories,
  serverId: archiveServerId,
  raw: {
    _streamUrlKey: breakServiceUri(base, ['clips', '${clip.id}.mp4']).toString(),
  },
);

/// Whether [item] is an Internet Archive clip from the break service.
bool isArchiveClip(MediaItem item) => item.serverId == archiveServerId;

/// Where to stream an Archive clip from; null for any other item.
String? archiveStreamUrl(MediaItem item) {
  if (!isArchiveClip(item)) return null;
  final url = item.raw?[_streamUrlKey];
  return url is String ? url : null;
}
