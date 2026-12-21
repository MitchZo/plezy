/// App-wide state for virtual channels: the active profile's channels, and
/// tuning to them.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../media/media_backend.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../media/media_server_client.dart';
import '../utils/app_logger.dart';
import 'channel_bugs.dart';
import 'channel_files.dart';
import 'channel_playback_controller.dart';
import 'channel_schedule.dart';
import 'commercial_breaks.dart';
import 'hub/channel_hub.dart';
import 'hub/hub_client.dart';
import 'hub/rooms.dart';
import 'lineup_resolver.dart';
import 'program_title.dart';
import 'reminders.dart';
import 'seasons.dart';
import 'server_preference.dart';
import 'virtual_channel.dart';
import 'virtual_channel_service.dart';
import 'virtual_channel_store.dart';

/// Owns the active profile's channel list and tunes to channels.
class VirtualChannelsProvider extends ChangeNotifier {
  VirtualChannelsProvider({
    required this._clients,
    VirtualChannelStore? store,
    VirtualChannelService? service,
    ChannelHub? hub,
    this._now = DateTime.now,
    this.joinUpcomingWithin = const Duration(minutes: 30),
  }) : _hub = hub ?? ChannelHub(),
       _ownsHub = hub == null {
    _store = store ?? VirtualChannelStore(hub: _hub, files: _files);
    unawaited(_store.tidyLocalLineups());
    _service = service ?? VirtualChannelService(resolver: _resolver, store: _store, now: _now);
    _hubChanges = _hub.changes.listen(_onHubChange);
    _hub.addListener(notifyListeners);
    rooms.addListener(notifyListeners);
  }

  /// What every TV in the house has on, through the channel hub.
  late final HouseholdRooms rooms = HouseholdRooms(_hub);

  /// The channel bugs (corner logos) the hub keeps.
  late final ChannelBugs bugs = ChannelBugs(_hub, _files);

  /// Reminders to switch this TV to a program when it starts. Made on first
  /// use (the app sets [ChannelReminders.onDue]).
  late final ChannelReminders reminders = () {
    _remindersMade = true;
    return ChannelReminders(now: _now)..addListener(notifyListeners);
  }();
  bool _remindersMade = false;

  /// The channel playing on this TV now, if any.
  String? get watchingChannelId => _watchingChannelId;
  String? _watchingChannelId;

  /// The channel with [id], if it is still there.
  VirtualChannel? channelById(String id) => _channels.where((c) => c.id == id).firstOrNull;

  final Map<String, MediaServerClient> Function() _clients;
  late final VirtualChannelStore _store;

  /// Where channels are shared with the other TVs, when one is found.
  final ChannelHub _hub;
  final bool _ownsHub;
  late final StreamSubscription<HubChange> _hubChanges;
  late final LineupResolver _resolver = LineupResolver(
    clients: _clients,
    goal: () => _quickStart ? CopyGoal.quickStart : CopyGoal.bestPicture,
    files: _files,
  );

  /// This TV's cache folder for channel data (see [ChannelFiles]).
  final ChannelFiles _files = ChannelFiles();
  late final VirtualChannelService _service;
  final DateTime Function() _now;

  /// When a channel is off air, a program starting within this long plays
  /// right away instead.
  final Duration joinUpcomingWithin;

  /// How long a schedule worked out ahead stays good for tuning in.
  static const _readyFor = Duration(minutes: 20);

  String? _profileId;
  List<VirtualChannel> _channels = const [];
  bool _quickStart = false;
  bool _keepDisplayMode = false;
  ChannelStartup _startup = ChannelStartup.picker;
  bool _ztvHome = true;
  DateTime? _lastBackup;
  bool _lastBackupLoaded = false;
  bool _startupTaken = false;
  final Completer<void> _firstLoad = Completer<void>();

  /// Schedules worked out ahead (by a tune, or [prepareNeighbors]), by
  /// channel id, so the next tune to the channel needs no work.
  final Map<String, ({ChannelRun run, DateTime at})> _ready = {};
  final Map<String, Future<ChannelRun?>> _working = {};
  int _readyGeneration = 0;

  /// Whether channels favor copies that start quickly: from servers away
  /// from home the lightest HD copy and version, played as it is, rather than
  /// the best picture at the player's default quality.
  bool get quickStart => _quickStart;

  Future<void> setQuickStart(bool value) async {
    if (value == _quickStart) return;
    _quickStart = value;
    // Lineups chose their copies with the old setting.
    clearCache();
    notifyListeners();
    await _store.saveQuickStart(value);
  }

  /// Whether the TV stays in its current display mode on channels rather
  /// than switching to match each program. Changes take effect the next time
  /// a channel is opened.
  bool get keepDisplayMode => _keepDisplayMode;

  Future<void> setKeepDisplayMode(bool value) async {
    if (value == _keepDisplayMode) return;
    _keepDisplayMode = value;
    notifyListeners();
    await _store.saveKeepDisplayMode(value);
  }

  /// How long a phone copy of the channels may go without renewing before
  /// the Channels tab suggests one.
  static const backupDue = Duration(days: 30);

  /// When a phone last downloaded the channel file from this TV, or null.
  DateTime? get lastBackup => _lastBackup;

  /// Whether to suggest backing the channels up: there are channels, and no
  /// phone copy for [backupDue]. False until the date is read.
  bool get backupSuggested =>
      _lastBackupLoaded &&
      _channels.isNotEmpty &&
      (_lastBackup == null || _now().difference(_lastBackup!) > backupDue);

  /// A phone just downloaded the channel file.
  Future<void> noteBackup() async {
    _lastBackup = _now();
    _lastBackupLoaded = true;
    notifyListeners();
    await _store.saveLastBackup(_lastBackup!);
  }

  /// Whether Ztv is the home screen, in place of Plezy's side menu (on TVs).
  bool get ztvHome => _ztvHome;

  Future<void> setZtvHome(bool value) async {
    if (value == _ztvHome) return;
    _ztvHome = value;
    notifyListeners();
    await _store.saveZtvHome(value);
  }

  ChannelStartup get startup => _startup;

  Future<void> setStartup(ChannelStartup mode) async {
    if (mode == _startup) return;
    _startup = mode;
    notifyListeners();
    await _store.saveStartup(mode);
  }

  /// Only the first profile loaded at launch can open a startup destination.
  Future<({bool guide, VirtualChannel? channel})?> takeStartup() async {
    if (_startupTaken) return null;
    _startupTaken = true;
    await _firstLoad.future.timeout(const Duration(seconds: 20), onTimeout: () {});
    final profile = _profileId;
    if (profile == null || _channels.isEmpty || _startup == ChannelStartup.picker) return null;
    if (_startup == ChannelStartup.guide) return (guide: true, channel: null);
    final id = await _store.loadLastChannel(profile);
    if (profile != _profileId || id == null) return null;
    final channel = channelById(id);
    return channel == null ? null : (guide: false, channel: channel);
  }

  Future<void> _rememberChannel(String id) async {
    final profile = _profileId;
    if (profile == null) return;
    try {
      await _store.saveLastChannel(profile, id);
    } catch (e, st) {
      appLogger.w('Could not remember the last channel', error: e, stackTrace: st);
    }
  }

  /// Whether channels are shared through the channel hub, and where it is.
  HubStatus get hubStatus => _hub.status;

  String? get hubAddress => _hub.address;

  HubSetting get hubSetting => _hub.setting;

  /// Look for the channel hub next to the media servers. Cheap to call
  /// often: it looks at most once a minute, and not at all once found.
  Future<void> findHub() => _hub.find(_hubHosts());

  /// Find the hub automatically, use an address, or turn sharing off. The
  /// channels shown switch to the hub's, or back to this TV's own.
  Future<void> setHubSetting(HubSetting setting) async {
    await _hub.changeSetting(setting, _hubHosts());
    await _reloadChannels();
  }

  List<String> _hubHosts() => hubHostsFrom([for (final client in _clients().values) ?serverUrlOf(client)]);

  Future<void> _reloadChannels() async {
    final profileId = _profileId;
    if (profileId == null) return;
    final loaded = await _store.load(profileId);
    if (_profileId != profileId) return;
    _channels = loaded;
    _forgetReady();
    notifyListeners();
  }

  void _onHubChange(HubChange change) {
    unawaited(rooms.onChange(change));
    if (change.path == '*' || change.path == 'channels') {
      unawaited(_reloadChannels());
    } else if (change.path.startsWith('playout/')) {
      // Another TV moved this channel's schedule on: the next tune works it
      // out again from theirs.
      _ready.remove(change.path.substring('playout/'.length));
    }
  }

  @override
  void dispose() {
    unawaited(_hubChanges.cancel());
    _hub.removeListener(notifyListeners);
    rooms
      ..removeListener(notifyListeners)
      ..dispose();
    if (_remindersMade) {
      reminders
        ..removeListener(notifyListeners)
        ..dispose();
    }
    if (_ownsHub) _hub.dispose();
    super.dispose();
  }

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
    _forgetReady();
    notifyListeners();
    if (profileId == null) return;
    final quickStart = await _store.loadQuickStart();
    if (quickStart != _quickStart) {
      _quickStart = quickStart;
      _service.clearCache();
    }
    _keepDisplayMode = await _store.loadKeepDisplayMode();
    _startup = await _store.loadStartup();
    _ztvHome = await _store.loadZtvHome();
    _lastBackup = await _store.loadLastBackup();
    _lastBackupLoaded = true;
    // Quick when there is no hub: a refused connection answers at once.
    await findHub();
    final loaded = await _store.load(profileId);
    if (_profileId != profileId) return;
    _channels = loaded;
    notifyListeners();
    if (!_firstLoad.isCompleted) _firstLoad.complete();
  }

  /// Add or update [channel] for the active profile.
  Future<void> save(VirtualChannel channel) async {
    final profileId = _profileId;
    if (profileId == null) return;
    _channels = await _store.upsert(profileId, channel);
    _forgetReady();
    notifyListeners();
  }

  /// Delete a channel of the active profile.
  Future<void> remove(String channelId) async {
    final profileId = _profileId;
    if (profileId == null) return;
    _channels = await _store.remove(profileId, channelId);
    _forgetReady();
    notifyListeners();
  }

  /// Every show on the connected servers, for the channel editor's picker.
  Future<List<MediaItem>> allShows() => _resolver.allShows();

  /// The playable clips of a break-clip collection, for the break preview.
  Future<List<MediaItem>> breakClips(VirtualChannel channel) => _service.breakClips(channel);

  /// The break service address to offer when commercial breaks or Archive
  /// clips are turned on: this build's default, else the break service port
  /// on a local Plex server's host. Null when there is neither.
  String? suggestedBreakService() => suggestedBreakServiceUrl(
    defined: definedBreakService,
    plexHosts: hubHostsFrom([
      for (final client in _clients().values)
        if (client.backend == MediaBackend.plex) ?serverUrlOf(client),
    ]),
  );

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

  final Map<String, Duration> _marathonLengths = {};

  /// How long each of [blocks] airs, by block id: a time slot's window, a
  /// marathon's movies added up (worked out once per collection and range).
  /// A marathon that can't be counted (its server offline) is left out.
  Future<Map<String, Duration>> blockLengths(List<ChannelBlock> blocks) async {
    final lengths = <String, Duration>{};
    for (final block in blocks) {
      switch (block) {
        case final TimeSlotBlock slot:
          lengths[block.id] = slot.length;
        case final MarathonBlock marathon:
          final key = [
            marathon.source.serverId,
            marathon.source.itemId,
            marathon.source.isPlaylist,
            marathon.order.id,
            marathon.fromIndex,
            marathon.toIndex,
          ].join('|');
          try {
            final known = _marathonLengths[key];
            if (known != null) {
              lengths[block.id] = known;
              continue;
            }
            final movies = await _resolver.resolveMarathon(marathon);
            final total = Duration(milliseconds: movies.fold<int>(0, (sum, m) => sum + (m.durationMs ?? 0)));
            if (total > Duration.zero) lengths[block.id] = _marathonLengths[key] = total;
          } catch (e, st) {
            appLogger.d('Virtual channels: could not count ${marathon.title}', error: e, stackTrace: st);
          }
      }
    }
    return lengths;
  }

  /// Every episode of [show], specials included, ignoring its episode filter.
  Future<List<MediaItem>> allEpisodes(ShowSource show) => _resolver.allEpisodes(show);

  /// Every movie on the connected servers, once per server, by title.
  Future<List<MediaItem>> allMovies() => _resolver.allMovies();

  /// The online server [serverId] names, for pictures; null when offline.
  MediaServerClient? clientFor(String? serverId) => serverId == null ? null : _clients()[serverId];

  /// Genre and tag names of shows, or with [movies] of movies, for the
  /// library browser.
  Future<({List<String> genres, List<String> tags})> facets({required bool movies}) =>
      _resolver.facets(movies ? MediaKind.movie : MediaKind.show);

  /// The collections of show or movie libraries, for the library browser.
  Future<List<CollectionSource>> collectionsOf({required bool movies}) =>
      _resolver.collectionsOf(movies ? MediaKind.movie : MediaKind.show);

  /// The titles of a collection, once per server, for the library browser.
  Future<List<MediaItem>> collectionTitles(CollectionSource source, {required bool movies}) =>
      _resolver.collectionTitles(source, movies ? MediaKind.movie : MediaKind.show);

  /// Every show or movie in a genre or with a tag, straight from the servers
  /// (filtered there, so nothing is missed), once per server.
  Future<List<MediaItem>> titlesIn({required bool movies, String? genre, String? tag}) => movies
      ? _resolver.resolveMovies(MovieRule(genres: [?genre]), mergeServers: false)
      : _resolver.resolveShows(ShowRule(genres: [?genre], tags: [?tag]), capped: false, mergeServers: false);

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

  /// Everything [pool] can play, the movies and episodes taken off by hand
  /// included, for the screen that lists a channel's lineup.
  Future<List<MediaItem>> lineupOf(ContentPool pool) => _resolver.resolvePool(pool, keepTakenOff: true);

  /// Forget cached lineups, e.g. after a library changed.
  void clearCache() {
    _service.clearCache();
    _marathonLengths.clear();
    _forgetReady();
  }

  void _forgetReady() {
    _readyGeneration++;
    _ready.clear();
    _working.clear();
  }

  /// [channel]'s schedule from its saved state through at least [until].
  Future<ChannelRun?> schedule(VirtualChannel channel, {DateTime? until}) async {
    final profileId = _profileId;
    if (profileId == null) return null;
    return _service.run(profileId, channel, until: until);
  }

  /// [channel]'s schedule covering now, kept for a few minutes so tuning to
  /// it soon after needs no more work (the channel list uses this).
  Future<ChannelRun?> scheduleNow(VirtualChannel channel) => _runNow(channel);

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
    final run = await _runNow(channel);
    if (run == null) return null;
    final now = _now();
    final onAir = run.run.programAt(now);
    if (onAir != null) return _target(run, onAir, onAir.offsetAt(now));
    return _upcoming(run, now);
  }

  /// See [ChannelPlaybackController.afterProgram].
  Future<ChannelTuneTarget?> _afterProgram(VirtualChannel channel, MediaItem finished) async {
    final run = await _runNow(channel);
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

  /// [channel]'s schedule covering now: one worked out in the last few
  /// minutes, or a fresh one. Only one is worked out at a time per channel,
  /// as each saves the channel's rotation.
  Future<ChannelRun?> _runNow(VirtualChannel channel) {
    final ready = _readyRun(channel);
    if (ready != null) return Future.value(ready);
    final working = _working[channel.id];
    if (working != null) return working;
    final generation = _readyGeneration;
    late final Future<ChannelRun?> future;
    future = () async {
      try {
        final run = await schedule(channel);
        // Kept only when nothing changed meanwhile (a save, another profile).
        if (run != null && generation == _readyGeneration) _ready[channel.id] = (run: run, at: _now());
        return run;
      } finally {
        _working.removeWhere((id, working) => id == channel.id && identical(working, future));
      }
    }();
    _working[channel.id] = future;
    return future;
  }

  /// A schedule of [channel] worked out lately that still reaches well past
  /// now, or null.
  ChannelRun? _readyRun(VirtualChannel channel) {
    final ready = _ready[channel.id];
    if (ready == null) return null;
    final now = _now();
    final programs = ready.run.run.programs;
    if (now.difference(ready.at) > _readyFor || now.isBefore(ready.at)) return null;
    // A schedule with nothing in it stays good: the channel has nothing on.
    if (programs.isNotEmpty && !programs.last.end.isAfter(now.add(joinUpcomingWithin))) return null;
    return ready.run;
  }

  /// Whether [channel] airs something now or soon, going by a schedule
  /// worked out lately; null when there is none to go by.
  bool? _knownOnAir(VirtualChannel channel) {
    final run = _readyRun(channel);
    if (run == null) return null;
    final now = _now();
    return run.run.programAt(now) != null || _upcoming(run, now) != null;
  }

  /// The channels [delta] steps from [from], one at a time, wrapping around:
  /// [from] itself is never one, and channels known to have nothing on are
  /// passed over.
  Iterable<VirtualChannel> _stepsFrom(VirtualChannel from, int delta) sync* {
    final channels = _channels;
    final index = channels.indexWhere((c) => c.id == from.id);
    if (index < 0 || channels.length < 2 || delta == 0) return;
    final direction = delta.sign;
    for (var step = 1; step < channels.length; step++) {
      final candidate = channels[(index + direction * step) % channels.length];
      if (_knownOnAir(candidate) == false) continue;
      yield candidate;
    }
  }

  /// See [ChannelPlaybackController.adjacent]. The [delta]th channel along
  /// is tuned; if it turns out to have nothing on, the ones after it.
  Future<ChannelTuneTarget?> _adjacent(VirtualChannel from, int delta) async {
    var skip = delta.abs() - 1;
    final candidates = _stepsFrom(from, delta).toList();
    if (candidates.isEmpty) return null;
    // More presses than channels: stop on the last one.
    if (skip >= candidates.length) skip = candidates.length - 1;
    for (final candidate in candidates.skip(skip)) {
      final target = await tune(candidate);
      if (target != null) return target;
    }
    return null;
  }

  /// See [ChannelPlaybackController.peek].
  ChannelPeek? _peek(VirtualChannel from, int delta) {
    final candidates = _stepsFrom(from, delta).toList();
    if (candidates.isEmpty) return null;
    final channel = candidates[(delta.abs() - 1).clamp(0, candidates.length - 1)];
    final run = _readyRun(channel);
    final now = _now();
    // As listed: an episode in parts around commercials is one program, on
    // through its commercials too. A break clip between programs is not
    // listed, and shows as itself.
    final listed = run?.guide(now) ?? const [];
    final onNow = listed.where((row) => row.$1.airsAt(now)).firstOrNull;
    final clip = onNow == null ? run?.run.programAt(now) : null;
    final after = onNow?.$1.end ?? clip?.end ?? now;
    final next = listed.where((row) => !row.$1.start.isBefore(after)).firstOrNull;
    return ChannelPeek(
      number: channel.number,
      name: channel.name,
      onAir: onNow?.$2 ?? (clip == null ? null : run!.itemFor(clip)),
      start: onNow?.$1.start ?? clip?.start,
      end: onNow?.$1.end ?? clip?.end,
      next: next?.$2,
      nextStart: next?.$1.start,
    );
  }

  /// See [ChannelPlaybackController.prepareNeighbors]: the nearest channel
  /// each way with something on gets its schedule worked out.
  Future<void> prepareNeighbors(VirtualChannel from) async {
    for (final direction in const [1, -1]) {
      for (final candidate in _stepsFrom(from, direction)) {
        try {
          final run = await _runNow(candidate);
          // Stop at the first channel with something on (or no profile).
          if (run == null || _knownOnAir(candidate) != false) break;
        } catch (e, st) {
          appLogger.d('Virtual channels: could not prepare ${candidate.name}', error: e, stackTrace: st);
          break;
        }
      }
    }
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
    // Off air until [program]: the player waits for its start.
    final startsAt = program.start.isAfter(_now()) ? program.start : null;
    final controller = _ChannelController(
      this,
      run.channel,
      startsAt: startsAt,
      upNext: _upNext(run, program),
      cutAt: program.continues ? program.itemEnd : null,
    );
    _prefetchBreaks(run, program);
    if (!_quickStart) return ChannelTuneTarget(controller: controller, item: item, offset: offset);
    // From a server away from home, the lightest HD version, at the viewer's
    // own quality setting as On Demand plays it: forcing the file as it is
    // fails where the server's remote limit (or Plex's relay) cannot carry
    // it. A local server sends any version as it is.
    final client = _clients()[item.serverId];
    final away = client != null && !isLocalServer(client);
    final version = away ? quickStartVersion(item) : null;
    return ChannelTuneTarget(
      controller: controller,
      item: item,
      offset: offset,
      mediaIndex: version?.index,
      mediaSourceId: version != null && item.backend != MediaBackend.plex ? version.version.id : null,
      playOriginal: !away,
    );
  }
}

/// Archive clips airing within this long after a program starts are cached
/// ahead by the break service.
const _prefetchWithin = Duration(minutes: 35);

extension on VirtualChannelsProvider {
  /// Ask the break service to cache the Archive clips of the breaks nearest
  /// after [program] starts (a few at most), so they start at once. Nothing
  /// for channels without Archive clips.
  void _prefetchBreaks(ChannelRun run, ScheduledProgram program) {
    final base = run.channel.breakServiceBase;
    if (run.channel.breakClips is! ArchiveBreakClips || base == null) return;
    final until = program.start.add(_prefetchWithin);
    var asked = 0;
    for (final p in run.run.programs) {
      if (asked >= 4 || p.start.isAfter(until)) break;
      if (!p.isFiller || p.start.isBefore(program.start)) continue;
      final item = run.itemFor(p);
      if (item == null || !isArchiveClip(item)) continue;
      _service.breaks.prefetch(base, item.id);
      asked++;
    }
  }

  /// See [ChannelPlaybackController.skipBreak].
  Future<ChannelTuneTarget?> _skipBreak(VirtualChannel channel) async {
    final run = await _runNow(channel);
    if (run == null) return null;
    final now = _now();
    for (final program in run.run.programs) {
      if (program.isFiller || !program.end.isAfter(now)) continue;
      // Already on (the break overran): joined partway in.
      final offset = program.start.isAfter(now) ? program.entryOffset : program.offsetAt(now);
      return _target(run, program, offset);
    }
    return null;
  }
}

/// For a break clip of [run], the program the break leads to; null for the
/// channel's own programs (or when nothing follows the break).
ChannelPeek? _upNext(ChannelRun run, ScheduledProgram program) {
  if (!program.isFiller) return null;
  final next = run.run.programs.where((p) => !p.isFiller && !p.start.isBefore(program.end)).firstOrNull;
  final item = next == null ? null : run.itemFor(next);
  if (next == null || item == null) return null;
  return ChannelPeek(number: run.channel.number, name: run.channel.name, next: item, nextStart: next.start);
}

class _ChannelController implements ChannelPlaybackController {
  _ChannelController(this._provider, this._channel, {this.startsAt, this.upNext, this.cutAt});

  final VirtualChannelsProvider _provider;
  final VirtualChannel _channel;

  @override
  final DateTime? startsAt;

  @override
  final ChannelPeek? upNext;

  @override
  final Duration? cutAt;

  @override
  Future<ChannelTuneTarget?> skipBreak() => _provider._skipBreak(_channel);

  @override
  String get channelId => _channel.id;

  @override
  String get channelName => _channel.name;

  @override
  int get channelNumber => _channel.number;

  // Channels never report progress or mark anything watched on their own;
  // the credits prompt does that when the viewer asks.
  @override
  bool get countsTowardHistory => false;

  @override
  void watching(MediaItem item, {VoidCallback? stop}) {
    if (_provider._watchingChannelId != _channel.id) unawaited(_provider._rememberChannel(_channel.id));
    _provider._watchingChannelId = _channel.id;
    final length = Duration(milliseconds: item.durationMs ?? 0);
    unawaited(
      _provider.rooms.watching(
        channelId: _channel.id,
        channelNumber: _channel.number,
        channelName: _channel.name,
        title: programTitle(item),
        // An upper bound: the next program, or closing the player, updates it.
        until: _provider._now().add(length > Duration.zero ? length : const Duration(hours: 1)),
        stop: stop,
      ),
    );
  }

  @override
  void stopped() {
    if (_provider._watchingChannelId == _channel.id) _provider._watchingChannelId = null;
    unawaited(_provider.rooms.stopped());
  }

  @override
  bool get keepDisplayMode => _provider.keepDisplayMode;

  @override
  Future<ChannelTuneTarget?> afterProgram(MediaItem finished) => _provider._afterProgram(_channel, finished);

  @override
  Future<ChannelTuneTarget?> adjacent(int delta) => _provider._adjacent(_channel, delta);

  @override
  ChannelPeek? peek(int delta) => _provider._peek(_channel, delta);

  @override
  void prepareNeighbors() => unawaited(_provider.prepareNeighbors(_channel));
}
