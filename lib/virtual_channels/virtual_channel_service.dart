/// Builds channel playouts from the servers, keeps them up to date, and
/// answers "what is on now?".
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../utils/app_logger.dart';
import 'break_service.dart';
import 'channel_schedule.dart';
import 'commercial_breaks.dart';
import 'guide_controls.dart';
import 'lineup_resolver.dart';
import 'seasons.dart';
import 'virtual_channel.dart';
import 'virtual_channel_store.dart';

/// What to play when tuning to a channel.
class TuneResult {
  const TuneResult({required this.channel, required this.program, required this.item, required this.offset});

  final VirtualChannel channel;
  final ScheduledProgram program;
  final MediaItem item;

  /// Where to start inside [item].
  final Duration offset;
}

/// One channel's schedule from now on, with the items it refers to.
class ChannelRun {
  const ChannelRun({
    required this.channel,
    required this.playout,
    required this.run,
    required this._items,
  });

  final VirtualChannel channel;
  final ChannelPlayout playout;
  final PlayoutRun run;
  final Map<String, MediaItem> _items;

  MediaItem? itemFor(ScheduledProgram program) => _items[program.entry.key];

  /// Programs overlapping `[from, to)` (to the end of the schedule without
  /// [to]), each with its item. Programs whose item is unknown, and break
  /// clips, are left out. An episode aired in parts around commercials is
  /// one program, from its first part's start to its last part's end.
  ///
  /// Anything that shows a program's times reads them from here: a part's
  /// own times stop at its commercial.
  List<(ScheduledProgram, MediaItem)> guide(DateTime from, [DateTime? to]) {
    final rows = <(ScheduledProgram, MediaItem)>[];
    var continuing = false;
    for (final program in run.programs) {
      if (program.isFiller) continue;
      if (to != null && !program.start.isBefore(to)) break;
      final item = _items[program.entry.key];
      if (item == null) continue;
      final open = continuing ? rows.lastOrNull?.$1 : null;
      if (open != null && open.entry.key == program.entry.key) {
        rows.last = (
          ScheduledProgram(
            entry: open.entry,
            start: open.start,
            end: program.end,
            source: open.source,
            entryOffset: open.entryOffset,
            blockId: open.blockId,
            continues: program.continues,
          ),
          item,
        );
      } else {
        rows.add((program, item));
      }
      continuing = program.continues;
    }
    return [
      for (final row in rows)
        if (row.$1.end.isAfter(from)) row,
    ];
  }

  /// Upcoming starts of a block, for the editor's preview.
  List<DateTime> nextAirings(String blockId, DateTime from, {int count = 3}) =>
      playout.nextAirings(blockId, from, count: count);
}

/// Resolves pools through a [LineupResolver], caches each for [lineupTtl]
/// (so newly added items join on their own), and saves every channel's
/// playout state through a [VirtualChannelStore] so rotations survive
/// restarts and never repeat an item early.
///
/// Lineups come from the first that has a fresh one: this TV's memory, the
/// channel hub (another TV resolved it), this TV's saved copy, then the
/// servers. One older than [lineupTtl] (up to [staleFor]) is used at once
/// while a fresh one loads in the background. When the servers fail, or come
/// back empty where there were items, the last good lineup stays on, however
/// old: a channel never goes blank because a server or the hub is away.
class VirtualChannelService {
  VirtualChannelService({
    required this._resolver,
    required this._store,
    this.lineupTtl = const Duration(hours: 6),
    this.staleFor = const Duration(days: 14),
    this.horizon = const Duration(hours: 24),
    this.utc = false,
    this._now = DateTime.now,
    int maxServerLoads = 3,
    BreakService? breaks,
  }) : _gate = _LoadGate(maxServerLoads),
       breaks = breaks ?? BreakService();

  /// The break service client: commercial break marks and Archive clips.
  final BreakService breaks;

  final LineupResolver _resolver;
  final VirtualChannelStore _store;
  final DateTime Function() _now;

  final Duration lineupTtl;

  /// How old a lineup may be and still be used while a fresh one loads.
  final Duration staleFor;

  /// At most this many lineups load from the servers at once, so 100
  /// channels don't send hundreds of requests together. Loads a viewer
  /// waits on go before background refreshes.
  final _LoadGate _gate;

  /// Lineups being refreshed in the background.
  final Set<String> _refreshing = {};

  /// How far ahead each run generates the schedule.
  final Duration horizon;

  /// Interpret block times in UTC instead of local time (for tests).
  final bool utc;

  final Map<String, _CachedItems> _cache = {};
  final Map<String, Future<_CachedItems>> _inFlight = {};

  /// Drop every cached lineup, e.g. after a library changed.
  void clearCache() => _cache.clear();

  /// Generate [channel]'s schedule from its saved state through at least
  /// [until], and save the advanced state. With [persist] false (a preview of
  /// unsaved edits) the saved state is read but left untouched.
  Future<ChannelRun> run(
    String profileId,
    VirtualChannel channel, {
    DateTime? until,
    bool refresh = false,
    bool persist = true,
  }) async {
    final items = <String, MediaItem>{};
    final lineupItems = channel.visiblePrograms(
      await _items('pool:${jsonEncode(channel.lineup.toJson())}', () {
        return _resolver.resolvePool(channel.lineup);
      }, refresh: refresh),
    );
    _addAll(items, lineupItems);

    final blocks = <PlayoutBlock>[];
    for (final block in channel.blocks) {
      switch (block) {
        case final MarathonBlock marathon:
          final movies = channel.visiblePrograms(
            await _items('marathon:${jsonEncode(marathon.toJson())}', () {
              return _resolver.resolveMarathon(marathon);
            }, refresh: refresh),
          );
          _addAll(items, movies);
          blocks.add(
            PlayoutBlock.marathon(id: marathon.id, recurrence: marathon.recurrence, entries: _entries(movies)),
          );
        case final TimeSlotBlock slot:
          final slotItems = channel.visiblePrograms(
            await _items('pool:${jsonEncode(slot.pool.toJson())}', () {
              return _resolver.resolvePool(slot.pool);
            }, refresh: refresh),
          );
          _addAll(items, slotItems);
          blocks.add(
            PlayoutBlock.timeSlot(
              id: slot.id,
              recurrence: slot.recurrence,
              lineup: Lineup(_entries(slotItems), order: slot.pool.order),
              slotLength: slot.length,
            ),
          );
      }
    }

    var seasons = const <SeasonalLineup>[];
    final plan = channel.seasonal;
    if (plan != null) {
      final byEntry = (await seasonalItems(
        plan,
        refresh: refresh,
      )).map((id, list) => MapEntry(id, channel.visiblePrograms(list)));
      for (final list in byEntry.values) {
        _addAll(items, list);
      }
      seasons = seasonalLineups(plan, byEntry, channel.lineup.order);
    } else if (channel.holidayEpisodes.enabled) {
      seasons = holidayEpisodeLineups(lineupItems, channel.holidayEpisodes, channel.lineup.order);
    }

    // Break clips only matter on a grid (never on a movie channel). A
    // collection that can't load leaves the breaks to the countdown rather
    // than taking the channel off air.
    final starts = channel.effectiveProgramStarts;
    final filler = starts == ProgramStarts.continuous
        ? const <MediaItem>[]
        : await breakClips(channel, refresh: refresh, programs: lineupItems);
    _addAll(items, filler);

    // Commercial breaks: where to cut into each episode, from the break
    // service. Nothing is asked of it unless the channel opted in.
    final commercials = channel.effectiveCommercialBreaks;
    final marks = <String, List<Duration>>{};
    final service = channel.breakServiceBase;
    if (commercials && service != null) {
      final feed = await breaks.marks(service);
      for (final item in items.values) {
        final cuts = confidentBreaks(item, feed[item.id]);
        if (cuts.isNotEmpty) marks[item.globalKey] = cuts;
      }
    }

    final playout = ChannelPlayout(
      channelId: channel.id,
      skippedAirings: channel.skippedAirings,
      lineup: Lineup(_entries(lineupItems), order: channel.lineup.order),
      seasons: seasons,
      blocks: blocks,
      utc: utc,
      programStarts: starts,
      filler: Lineup(_entries(filler)),
      commercialBreaks: commercials,
      breakMarks: marks,
    );
    // With a channel hub, another TV may advance the same channel at the
    // same moment: start again from its state when it does, so every TV airs
    // the same schedule.
    PlayoutRun? result;
    for (var attempt = 0; attempt < 4; attempt++) {
      final saved = await _store.loadPlayoutEntry(profileId, channel.id);
      result = playout.run(saved.state, _now(), horizon: horizon, until: until);
      if (!persist) break;
      final unchanged =
          saved.state != null && jsonEncode(saved.state!.toJson()) == jsonEncode(result.committed.toJson());
      if (unchanged) break;
      if (await _store.savePlayoutIf(profileId, channel.id, result.committed, rev: saved.rev)) break;
    }
    return ChannelRun(channel: channel, playout: playout, run: result!, items: items);
  }

  /// The clips that fill [channel]'s breaks: a Plex collection's, or the
  /// break service's Internet Archive clips. Empty when it has none or they
  /// can't load (its breaks then show the countdown).
  ///
  /// Archive clips are narrowed to the channel's choice: the ones that suit
  /// its [programs] (their era and audience), any, or picked categories.
  Future<List<MediaItem>> breakClips(
    VirtualChannel channel, {
    bool refresh = false,
    Iterable<MediaItem> programs = const [],
  }) async {
    switch (channel.breakClips) {
      case null:
        return const [];
      case PlexBreakClips(:final collection):
        try {
          return await _items('filler:${jsonEncode(collection.toJson())}', () {
            return _resolver.resolveCollection(collection);
          }, refresh: refresh);
        } catch (e, st) {
          appLogger.w('Virtual channels: could not load break clips for ${channel.name}', error: e, stackTrace: st);
          return const [];
        }
      case ArchiveBreakClips(:final match, :final categories):
        final service = channel.breakServiceBase;
        if (service == null) return const [];
        return chooseArchiveClips(
          await breaks.archiveClips(service),
          matchChannel: match == ArchiveClipMatch.channel,
          categories: match == ArchiveClipMatch.categories ? categories : const [],
          profile: channelProfile(programs),
          now: _now(),
        );
    }
  }

  /// The movies and episodes of each season and holiday of [plan], by id.
  /// The candidates (every movie, every episode of its shows) are fetched
  /// once and cached; matching them is quick.
  Future<Map<String, List<MediaItem>>> seasonalItems(SeasonalPlan plan, {bool refresh = false}) async {
    // The candidates can be a whole library: kept in memory only, never
    // shared or saved. What is kept and shared is each season's matches.
    Future<List<MediaItem>> loadCandidates() async => [
      if (plan.movies)
        ...await _items(
          'all-movies',
          () => _resolver.resolveMovies(const MovieRule()),
          refresh: refresh,
          keep: false,
        ),
      if (plan.episodes)
        ...await _items(
          'episodes:${jsonEncode([for (final s in plan.shows) s.toJson()])}',
          () => _resolver.allEpisodesOf(plan.shows),
          refresh: refresh,
          keep: false,
        ),
    ];
    Future<List<MediaItem>>? candidates;
    Future<List<MediaItem>> allCandidates() => candidates ??= loadCandidates();
    // Some servers only rate the series. Fetch its rating once per library
    // scan, only when a matching episode needs it.
    Future<Map<(String?, String), String?>>? ratings;
    Future<Map<(String?, String), String?>> showRatings() async {
      final shows = await _items('season-show-ratings', _resolver.allShows, refresh: refresh, keep: false);
      return {for (final show in shows) (show.serverId, show.id): show.contentRating};
    }

    final planKey = {
      'movies': plan.movies,
      'episodes': plan.episodes,
      'shows': [for (final s in plan.shows) s.toJson()],
    };
    final result = <String, List<MediaItem>>{};
    for (final entry in plan.entries) {
      final key = 'season:${jsonEncode({...planKey, 'entry': entry.toJson()})}';
      result[entry.id] = await _items(
        key,
        () async {
          final listedPool = ContentPool(sources: entry.sources);
          final listed = entry.sources.isEmpty
              ? const <MediaItem>[]
              : await _items('pool:${jsonEncode(listedPool.toJson())}', () {
                  return _resolver.resolvePool(listedPool);
                }, refresh: refresh);
          final matches = seasonItems(entry, await allCandidates(), listed: listed);
          if (entry.excludedContentRatings.isEmpty) return matches;
          final excluded = entry.excludedContentRatings.map(seasonalRating).toSet();
          final allowed = <MediaItem>[];
          for (final item in matches) {
            var rating = item.contentRating;
            if (item.kind == MediaKind.episode &&
                item.grandparentId != null &&
                (rating == null || rating.trim().isEmpty)) {
              final byShow = await (ratings ??= showRatings());
              rating = byShow[(item.serverId, item.grandparentId!)];
            }
            if (!excluded.contains(seasonalRating(rating))) allowed.add(item);
          }
          return allowed;
        },
        refresh: refresh,
        gated: false,
      );
    }
    return result;
  }

  /// What [channel] is airing now, or null when it is off air.
  Future<TuneResult?> tune(String profileId, VirtualChannel channel) async {
    final now = _now();
    final channelRun = await run(profileId, channel);
    final program = channelRun.run.programAt(now);
    if (program == null) return null;
    final item = channelRun.itemFor(program);
    if (item == null) return null;
    return TuneResult(channel: channel, program: program, item: item, offset: program.offsetAt(now));
  }

  bool _fresh(_CachedItems c) => _now().difference(c.at) < lineupTtl;

  /// [key]'s lineup from the hub or this TV's copy (the newer of the two),
  /// else from the servers. See the class notes for the order and fallbacks.
  Future<_CachedItems> _loadItems(
    String key,
    Future<List<MediaItem>> Function() load, {
    required bool refresh,
    required _CachedItems? memory,
    required bool keep,
    required bool gated,
  }) async {
    var best = memory;
    void consider(({List<MediaItem> items, DateTime at})? copy) {
      if (copy != null && (best == null || copy.at.isAfter(best!.at))) best = _CachedItems(copy.items, copy.at);
    }

    if (keep) {
      if (!refresh) {
        final shared = await _store.loadSharedLineup(key);
        consider(shared);
        if (shared != null && _fresh(best!)) {
          // Keep this TV's copy current, for when the hub is away.
          unawaited(_store.saveLocalLineup(key, shared.items, shared.at));
          return best!;
        }
      }
      consider(await _store.loadLocalLineup(key));
    }
    final found = best;
    if (!refresh && found != null) {
      if (_fresh(found)) return found;
      if (_now().difference(found.at) < staleFor) {
        _refreshLater(key, load, fallback: found, keep: keep, gated: gated);
        return found;
      }
    }
    return _resolve(key, load, fallback: found, keep: keep, gated: gated, background: false);
  }

  /// Load [key] from the servers; with [fallback], keep it when they fail.
  Future<_CachedItems> _resolve(
    String key,
    Future<List<MediaItem>> Function() load, {
    required _CachedItems? fallback,
    required bool keep,
    required bool gated,
    required bool background,
  }) async {
    final List<MediaItem> items;
    try {
      items = gated ? await _gate.run(load, background: background) : await load();
    } catch (e, st) {
      if (fallback == null) rethrow;
      appLogger.w('Virtual channels: servers did not answer; keeping the last lineup', error: e, stackTrace: st);
      return fallback;
    }
    // Nothing where there were items: most likely the servers are away (a
    // resolver leaves out what it can't reach). Keep the last good lineup.
    if (items.isEmpty && fallback != null && fallback.items.isNotEmpty) {
      appLogger.w('Virtual channels: a lineup came back empty; keeping the last one');
      return fallback;
    }
    final at = _now();
    if (keep) {
      unawaited(_store.saveSharedLineup(key, items, at));
      unawaited(_store.saveLocalLineup(key, items, at));
    }
    return _CachedItems(items, at);
  }

  /// Refresh [key] in the background; the next run picks it up.
  void _refreshLater(
    String key,
    Future<List<MediaItem>> Function() load, {
    required _CachedItems fallback,
    required bool keep,
    required bool gated,
  }) {
    if (!_refreshing.add(key)) return;
    _cache[key] = fallback;
    unawaited(() async {
      try {
        _cache[key] = await _resolve(key, load, fallback: fallback, keep: keep, gated: gated, background: true);
      } catch (e) {
        appLogger.d('Virtual channels: a background lineup refresh failed', error: e);
      } finally {
        _refreshing.remove(key);
      }
    }());
  }

  static List<ScheduleEntry> _entries(List<MediaItem> items) => [for (final item in items) scheduleEntryFor(item)];

  static void _addAll(Map<String, MediaItem> into, List<MediaItem> items) {
    for (final item in items) {
      into[item.globalKey] = item;
    }
  }

  /// Cached items for [key]; the key embeds the source definition, so an
  /// edited channel never plays a stale lineup. With a channel hub, a lineup
  /// another TV resolved recently is used instead of resolving it again, and
  /// one resolved here is shared.
  ///
  /// With [keep] false the lineup stays in memory only (too large to share
  /// or save); [gated] false for one made from other lineups, whose own
  /// loads take their turns at the servers.
  Future<List<MediaItem>> _items(
    String key,
    Future<List<MediaItem>> Function() load, {
    required bool refresh,
    bool keep = true,
    bool gated = true,
  }) async {
    final cached = _cache[key];
    if (!refresh && cached != null && (_fresh(cached) || _refreshing.contains(key))) return cached.items;
    final pending = _inFlight[key];
    if (pending != null) return (await pending).items;
    final future = _loadItems(key, load, refresh: refresh, memory: cached, keep: keep, gated: gated);
    _inFlight[key] = future;
    try {
      final result = await future;
      // A background refresh may have finished first: keep the newer one.
      if (!(_cache[key]?.at.isAfter(result.at) ?? false)) _cache[key] = result;
      return result.items;
    } finally {
      // Already awaited above; removing it only ends the de-duplication.
      _inFlight.remove(key)?.ignore();
    }
  }
}

/// Lets at most [max] loads run at once; queued loads a viewer waits on go
/// before background ones.
class _LoadGate {
  _LoadGate(this.max);

  final int max;
  int _running = 0;
  final Queue<Completer<void>> _waiting = Queue();
  final Queue<Completer<void>> _waitingBackground = Queue();

  Future<T> run<T>(Future<T> Function() task, {bool background = false}) async {
    if (_running >= max) {
      final turn = Completer<void>();
      (background ? _waitingBackground : _waiting).add(turn);
      await turn.future;
    } else {
      _running++;
    }
    try {
      return await task();
    } finally {
      // Hand the slot straight to the next in line, or free it.
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else if (_waitingBackground.isNotEmpty) {
        _waitingBackground.removeFirst().complete();
      } else {
        _running--;
      }
    }
  }
}

class _CachedItems {
  const _CachedItems(this.items, this.at);

  final List<MediaItem> items;
  final DateTime at;
}
