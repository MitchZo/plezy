/// Builds channel playouts from the servers, keeps them up to date, and
/// answers "what is on now?".
library;

import 'dart:async';
import 'dart:convert';

import '../media/media_item.dart';
import 'channel_schedule.dart';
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

  /// Programs overlapping `[from, to)`, each with its item. Programs whose
  /// item is unknown are left out.
  List<(ScheduledProgram, MediaItem)> guide(DateTime from, DateTime to) => [
    for (final program in run.between(from, to))
      if (_items[program.entry.key] case final item?) (program, item),
  ];

  /// Upcoming starts of a block, for the editor's preview.
  List<DateTime> nextAirings(String blockId, DateTime from, {int count = 3}) =>
      playout.nextAirings(blockId, from, count: count);
}

/// Resolves pools through a [LineupResolver], caches each for [lineupTtl]
/// (so newly added items join on their own), and saves every channel's
/// playout state through a [VirtualChannelStore] so rotations survive
/// restarts and never repeat an item early.
class VirtualChannelService {
  VirtualChannelService({
    required this._resolver,
    required this._store,
    this.lineupTtl = const Duration(hours: 6),
    this.horizon = const Duration(hours: 24),
    this.utc = false,
    this._now = DateTime.now,
  });

  final LineupResolver _resolver;
  final VirtualChannelStore _store;
  final DateTime Function() _now;

  final Duration lineupTtl;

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
    final lineupItems = await _items('pool:${jsonEncode(channel.lineup.toJson())}', () {
      return _resolver.resolvePool(channel.lineup);
    }, refresh: refresh);
    _addAll(items, lineupItems);

    final blocks = <PlayoutBlock>[];
    for (final block in channel.blocks) {
      switch (block) {
        case final MarathonBlock marathon:
          final movies = await _items('marathon:${jsonEncode(marathon.toJson())}', () {
            return _resolver.resolveMarathon(marathon);
          }, refresh: refresh);
          _addAll(items, movies);
          blocks.add(
            PlayoutBlock.marathon(id: marathon.id, recurrence: marathon.recurrence, entries: _entries(movies)),
          );
        case final TimeSlotBlock slot:
          final slotItems = await _items('pool:${jsonEncode(slot.pool.toJson())}', () {
            return _resolver.resolvePool(slot.pool);
          }, refresh: refresh);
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
      final byEntry = await seasonalItems(plan, refresh: refresh);
      for (final list in byEntry.values) {
        _addAll(items, list);
      }
      seasons = seasonalLineups(plan, byEntry, channel.lineup.order);
    } else if (channel.holidayEpisodes.enabled) {
      seasons = holidayEpisodeLineups(lineupItems, channel.holidayEpisodes, channel.lineup.order);
    }

    final playout = ChannelPlayout(
      channelId: channel.id,
      lineup: Lineup(_entries(lineupItems), order: channel.lineup.order),
      seasons: seasons,
      blocks: blocks,
      utc: utc,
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

  /// The movies and episodes of each season and holiday of [plan], by id.
  /// The candidates (every movie, every episode of its shows) are fetched
  /// once and cached; matching them is quick.
  Future<Map<String, List<MediaItem>>> seasonalItems(SeasonalPlan plan, {bool refresh = false}) async {
    final candidates = <MediaItem>[
      if (plan.movies)
        ...await _items('all-movies', () => _resolver.resolveMovies(const MovieRule()), refresh: refresh),
      if (plan.episodes)
        ...await _items(
          'episodes:${jsonEncode([for (final s in plan.shows) s.toJson()])}',
          () => _resolver.allEpisodesOf(plan.shows),
          refresh: refresh,
        ),
    ];
    final result = <String, List<MediaItem>>{};
    for (final entry in plan.entries) {
      final listedPool = ContentPool(sources: entry.sources);
      final listed = entry.sources.isEmpty
          ? const <MediaItem>[]
          : await _items('pool:${jsonEncode(listedPool.toJson())}', () {
              return _resolver.resolvePool(listedPool);
            }, refresh: refresh);
      result[entry.id] = seasonItems(entry, candidates, listed: listed);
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

  Future<_CachedItems> _loadItems(
    String key,
    Future<List<MediaItem>> Function() load, {
    required bool refresh,
  }) async {
    if (!refresh) {
      final shared = await _store.loadSharedLineup(key);
      if (shared != null && _now().difference(shared.at) < lineupTtl) return _CachedItems(shared.items, shared.at);
    }
    final items = await load();
    final at = _now();
    unawaited(_store.saveSharedLineup(key, items, at));
    return _CachedItems(items, at);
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
  Future<List<MediaItem>> _items(String key, Future<List<MediaItem>> Function() load, {required bool refresh}) async {
    final cached = _cache[key];
    if (!refresh && cached != null && _now().difference(cached.at) < lineupTtl) return cached.items;
    final pending = _inFlight[key];
    if (pending != null) return (await pending).items;
    final future = _loadItems(key, load, refresh: refresh);
    _inFlight[key] = future;
    try {
      final result = await future;
      _cache[key] = result;
      return result.items;
    } finally {
      // Already awaited above; removing it only ends the de-duplication.
      _inFlight.remove(key)?.ignore();
    }
  }
}

class _CachedItems {
  const _CachedItems(this.items, this.at);

  final List<MediaItem> items;
  final DateTime at;
}
