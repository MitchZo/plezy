/// App-wide state for virtual channels: the active profile's channels, and
/// tuning to them.
library;

import 'package:flutter/foundation.dart';

import '../media/media_item.dart';
import '../media/media_server_client.dart';
import 'channel_playback_controller.dart';
import 'channel_schedule.dart';
import 'lineup_resolver.dart';
import 'seasons.dart';
import 'virtual_channel.dart';
import 'virtual_channel_service.dart';
import 'virtual_channel_store.dart';

/// Owns the active profile's channel list and tunes to channels.
class VirtualChannelsProvider extends ChangeNotifier {
  VirtualChannelsProvider({
    required this._clients,
    VirtualChannelStore? store,
    VirtualChannelService? service,
    this._now = DateTime.now,
    this.joinUpcomingWithin = const Duration(minutes: 30),
  }) : _store = store ?? VirtualChannelStore() {
    _service = service ?? VirtualChannelService(resolver: _resolver, store: _store, now: _now);
  }

  final Map<String, MediaServerClient> Function() _clients;
  final VirtualChannelStore _store;
  late final LineupResolver _resolver = LineupResolver(clients: _clients);
  late final VirtualChannelService _service;
  final DateTime Function() _now;

  /// When a channel is off air, a program starting within this long plays
  /// right away instead.
  final Duration joinUpcomingWithin;

  String? _profileId;
  List<VirtualChannel> _channels = const [];

  List<VirtualChannel> get channels => _channels;

  bool get hasChannels => _channels.isNotEmpty;

  /// The servers channels can draw from (every visible, online server), by
  /// name.
  List<({String id, String name})> servers() {
    final result = [
      for (final MapEntry(:key, :value) in _clients().entries)
        (id: key, name: (value.serverName?.trim().isNotEmpty ?? false) ? value.serverName!.trim() : key),
    ];
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  /// Switch to [profileId]'s channels. Called when the active profile changes.
  Future<void> setActiveProfileId(String? profileId) async {
    if (profileId == _profileId) return;
    _profileId = profileId;
    _channels = const [];
    notifyListeners();
    if (profileId == null) return;
    final loaded = await _store.load(profileId);
    if (_profileId != profileId) return;
    _channels = loaded;
    notifyListeners();
  }

  /// Add or update [channel] for the active profile.
  Future<void> save(VirtualChannel channel) async {
    final profileId = _profileId;
    if (profileId == null) return;
    _channels = await _store.upsert(profileId, channel);
    notifyListeners();
  }

  /// Delete a channel of the active profile.
  Future<void> remove(String channelId) async {
    final profileId = _profileId;
    if (profileId == null) return;
    _channels = await _store.remove(profileId, channelId);
    notifyListeners();
  }

  /// Every show on the connected servers, for the channel editor's picker.
  Future<List<MediaItem>> allShows() => _resolver.allShows();

  /// Which of [copies] of one show (on different servers) a channel should
  /// air: a local server's copy, otherwise the best picture.
  Future<MediaItem> preferredCopy(List<MediaItem> copies) => _resolver.preferredCopy(copies);

  /// Genre and tag names used by shows on the connected servers.
  Future<({List<String> genres, List<String> tags})> showFacets() => _resolver.showFacets();

  /// The shows [rule] matches, by title, without its cap.
  Future<List<MediaItem>> showsMatching(ShowRule rule) => _resolver.resolveShows(rule, capped: false);

  /// Every collection and video playlist on the connected servers, by title.
  Future<List<({CollectionSource source, String server})>> allCollections() => _resolver.allCollections();

  /// The movies a marathon from [source] would choose from, in [order]:
  /// release date, or the collection's own order.
  Future<List<MediaItem>> marathonMovies(CollectionSource source, MarathonOrder order) async {
    final items = await _resolver.resolveCollection(source);
    return order == MarathonOrder.releaseDate ? sortByRelease(items) : items;
  }

  /// Every episode of [show], specials included, ignoring its episode filter.
  Future<List<MediaItem>> allEpisodes(ShowSource show) => _resolver.allEpisodes(show);

  /// Every movie on the connected servers, once per server, by title.
  Future<List<MediaItem>> allMovies() => _resolver.allMovies();

  /// Which of [copies] of one movie a channel should air: a local server's
  /// copy, otherwise the best picture.
  MediaItem preferredMovieCopy(List<MediaItem> copies) => _resolver.preferredMovieCopy(copies);

  /// Each season's and holiday's movies and episodes, by id, for the
  /// seasonal editor.
  Future<Map<String, List<MediaItem>>> seasonPreview(SeasonalPlan plan) => _service.seasonalItems(plan);

  /// The holiday episodes among what [pool] airs, by holiday id, for a show
  /// channel's "Holiday episodes" settings.
  Future<Map<String, List<MediaItem>>> holidayEpisodesPreview(ContentPool pool, HolidayEpisodes settings) async =>
      holidayEpisodesOf(await _resolver.resolvePool(pool), settings);

  /// The playable items [pool] would air, for the editor's preview.
  Future<List<MediaItem>> preview(ContentPool pool) => _resolver.resolvePool(pool);

  /// Forget cached lineups, e.g. after a library changed.
  void clearCache() => _service.clearCache();

  /// [channel]'s schedule from its saved state through at least [until].
  Future<ChannelRun?> schedule(VirtualChannel channel, {DateTime? until}) async {
    final profileId = _profileId;
    if (profileId == null) return null;
    return _service.run(profileId, channel, until: until);
  }

  /// What an unsaved [draft] of a channel would air from now through
  /// [until], continuing the saved channel's rotation when it has one;
  /// nothing is saved.
  Future<ChannelRun?> previewSchedule(VirtualChannel draft, {required DateTime until}) async {
    final profileId = _profileId;
    if (profileId == null) return null;
    return _service.run(profileId, draft, until: until, persist: false);
  }

  /// What to open when tuning to [channel] now, or null when nothing airs
  /// now or soon.
  Future<ChannelTuneTarget?> tune(VirtualChannel channel) async {
    final run = await schedule(channel);
    if (run == null) return null;
    final now = _now();
    final onAir = run.run.programAt(now);
    if (onAir != null) return _target(run, onAir, onAir.offsetAt(now));
    return _upcoming(run, now);
  }

  /// See [ChannelPlaybackController.afterProgram].
  Future<ChannelTuneTarget?> _afterProgram(VirtualChannel channel, MediaItem finished) async {
    final run = await schedule(channel);
    if (run == null) return null;
    final now = _now();
    final onAir = run.run.programAt(now);
    if (onAir == null) return _upcoming(run, now);
    if (run.itemFor(onAir)?.globalKey != finished.globalKey) return _target(run, onAir, onAir.offsetAt(now));
    // The finished item is still scheduled (it ended early): start the next
    // program from the top.
    for (final program in run.run.programs) {
      if (!program.start.isBefore(onAir.end)) return _target(run, program, program.entryOffset);
    }
    return null;
  }

  /// See [ChannelPlaybackController.adjacent].
  Future<ChannelTuneTarget?> _adjacent(VirtualChannel from, int delta) async {
    final channels = _channels;
    final index = channels.indexWhere((c) => c.id == from.id);
    if (index < 0 || channels.length < 2 || delta == 0) return null;
    for (var step = 1; step < channels.length; step++) {
      final candidate = channels[(index + delta * step) % channels.length];
      final target = await tune(candidate);
      if (target != null) return target;
    }
    return null;
  }

  ChannelTuneTarget? _upcoming(ChannelRun run, DateTime now) {
    for (final program in run.run.programs) {
      if (program.start.isAfter(now)) {
        if (program.start.difference(now) > joinUpcomingWithin) return null;
        return _target(run, program, program.entryOffset);
      }
    }
    return null;
  }

  ChannelTuneTarget? _target(ChannelRun run, ScheduledProgram program, Duration offset) {
    final item = run.itemFor(program);
    if (item == null) return null;
    return ChannelTuneTarget(controller: _ChannelController(this, run.channel), item: item, offset: offset);
  }
}

class _ChannelController implements ChannelPlaybackController {
  _ChannelController(this._provider, this._channel);

  final VirtualChannelsProvider _provider;
  final VirtualChannel _channel;

  @override
  String get channelName => _channel.name;

  @override
  int get channelNumber => _channel.number;

  // Channels never report progress or mark anything watched on their own;
  // the credits prompt does that when the viewer asks.
  @override
  bool get countsTowardHistory => false;

  @override
  Future<ChannelTuneTarget?> afterProgram(MediaItem finished) => _provider._afterProgram(_channel, finished);

  @override
  Future<ChannelTuneTarget?> adjacent(int delta) => _provider._adjacent(_channel, delta);
}
