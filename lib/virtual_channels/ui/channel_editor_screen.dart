import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../block_times.dart';
import '../virtual_channel.dart';
import '../virtual_channel_store.dart';
import '../virtual_channels_provider.dart';
import 'block_editor_screen.dart';
import 'collection_choice.dart';
import 'editor_widgets.dart';
import 'show_details_screen.dart';
import 'show_picker_screen.dart';
import 'show_rule_screen.dart';

/// Genres offered for movie channels. Plex, Jellyfin and Emby use these names.
const movieGenres = [
  'Action',
  'Adventure',
  'Animation',
  'Comedy',
  'Crime',
  'Documentary',
  'Drama',
  'Family',
  'Fantasy',
  'History',
  'Horror',
  'Music',
  'Mystery',
  'Romance',
  'Science Fiction',
  'Thriller',
  'War',
  'Western',
];

/// First years of the decades offered for movie channels.
const movieDecades = [1940, 1950, 1960, 1970, 1980, 1990, 2000, 2010, 2020];

/// Minimum ratings offered for movie channels, on the servers' 0–10 scale.
const movieMinRatings = [5.0, 6.0, 6.5, 7.0, 7.5, 8.0];

/// Longest runtimes offered for movie channels, in minutes.
const movieMaxMinutes = [90, 105, 120, 150, 180];

/// Content ratings offered to leave out of movie channels.
const movieContentRatings = ['G', 'PG', 'PG-13', 'R', 'NC-17', 'NR', 'Unrated'];

enum _ContentKind { shows, movies }

/// Creates or edits a virtual channel: what it plays, in what order, and
/// whether it counts toward watch history. Blocks (time slots, marathons) on
/// an existing channel are kept as they are.
class ChannelEditorScreen extends StatefulWidget {
  const ChannelEditorScreen({super.key, this.channel});

  /// The channel to edit, or null for a new one.
  final VirtualChannel? channel;

  @override
  State<ChannelEditorScreen> createState() => _ChannelEditorScreenState();
}

class _ChannelEditorScreenState extends State<ChannelEditorScreen> {
  late String _name;
  late int _number;
  _ContentKind _kind = _ContentKind.shows;
  final List<ShowSource> _shows = [];

  /// Shows chosen by genre or tag.
  final List<ShowRuleSource> _showRules = [];

  /// Collections and playlists, played whatever the channel plays otherwise.
  final List<CollectionPoolSource> _collections = [];
  bool _loadingCollections = false;

  /// Movies picked by hand for a movie channel.
  final List<MovieSource> _movies = [];
  final Set<String> _genres = {};

  /// Release-year bounds; a decade when [_yearFrom] is a multiple of ten and
  /// [_yearTo] nine years on.
  int? _yearFrom;
  int? _yearTo;
  double? _minRating;
  int? _maxMinutes;
  bool _unwatchedOnly = false;
  final Set<String> _excludedRatings = {};

  /// Servers a movie channel draws from; empty for every server.
  final Set<String> _serverIds = {};

  /// Whether the channel being edited already plays movies by genre/decade.
  bool _hasMovieRule = false;

  /// Whether a filter that chooses movies is set: genre, years or minimum
  /// rating. The others (runtime, unwatched, left-out ratings, servers) only
  /// narrow what those choose.
  bool get _hasMovieFilters => _genres.isNotEmpty || _yearFrom != null || _yearTo != null || _minRating != null;

  /// Whether a movie channel also plays the movies its filters match. Without
  /// a choosing filter, a channel of picked movies plays just those; with no
  /// picks either, every movie (narrowed by the other filters).
  bool get _playsMatchingMovies => _hasMovieFilters || _movies.isEmpty;
  PoolOrder _order = PoolOrder.shuffle;
  bool _countsTowardHistory = false;

  /// Time slots and marathons, in the order they were added.
  final List<ChannelBlock> _blocks = [];

  /// Sources this editor cannot show yet (e.g. show rules); kept on save.
  final List<PoolSource> _otherSources = [];

  String? _preview;
  int _previewGeneration = 0;
  Timer? _previewDebounce;

  bool get _isNew => widget.channel == null;

  @override
  void initState() {
    super.initState();
    final provider = context.read<VirtualChannelsProvider>();
    final channel = widget.channel;
    _name = channel?.name ?? '';
    _number = channel?.number ?? nextFreeChannelNumber(provider.channels);
    _countsTowardHistory = channel?.countsTowardHistory ?? false;
    if (channel != null) {
      _blocks.addAll(channel.blocks);
      _order = channel.lineup.order;
      for (final source in channel.lineup.sources) {
        switch (source) {
          case final ShowSource show:
            _shows.add(show);
          case final ShowRuleSource rule:
            _showRules.add(rule);
          case final CollectionPoolSource collection:
            _collections.add(collection);
          case final MovieSource movie:
            _kind = _ContentKind.movies;
            _movies.add(movie);
          case MovieRuleSource(:final rule) when _shows.isEmpty && !_hasMovieRule:
            _kind = _ContentKind.movies;
            _hasMovieRule = true;
            _genres.addAll(rule.genres);
            _yearFrom = rule.yearFrom;
            _yearTo = rule.yearTo;
            _minRating = rule.minRating;
            _maxMinutes = rule.maxDurationMinutes;
            _unwatchedOnly = rule.unwatchedOnly;
            _excludedRatings.addAll(rule.excludedContentRatings);
            _serverIds.addAll(rule.serverIds);
          default:
            _otherSources.add(source);
        }
      }
    }
    _schedulePreview();
  }

  @override
  void dispose() {
    _previewDebounce?.cancel();
    super.dispose();
  }

  ContentPool _pool() {
    final sources = <PoolSource>[
      if (_kind == _ContentKind.shows) ...[..._shows, ..._showRules],
      if (_kind == _ContentKind.movies) ..._movies,
      if (_kind == _ContentKind.movies && _playsMatchingMovies)
        MovieRuleSource(
          MovieRule(
            genres: _genres.toList(),
            yearFrom: _yearFrom,
            yearTo: _yearTo,
            minRating: _minRating,
            maxDurationMinutes: _maxMinutes,
            unwatchedOnly: _unwatchedOnly,
            excludedContentRatings: _excludedRatings.toList(),
            serverIds: _serverIds.toList(),
          ),
        ),
      ..._collections,
      ..._otherSources,
    ];
    final order = _kind == _ContentKind.movies && _order == PoolOrder.alternateShows ? PoolOrder.shuffle : _order;
    return ContentPool(sources: sources, order: order);
  }

  void _update(VoidCallback change) {
    setState(change);
    _schedulePreview();
  }

  void _schedulePreview() {
    _previewDebounce?.cancel();
    _previewDebounce = Timer(const Duration(milliseconds: 400), () => unawaited(_loadPreview()));
  }

  Future<void> _loadPreview() async {
    final pool = _pool();
    final generation = ++_previewGeneration;
    if (pool.isEmpty) {
      setState(() => _preview = t.virtualChannels.previewNothing);
      return;
    }
    setState(() => _preview = t.virtualChannels.previewCounting);
    try {
      final items = await context.read<VirtualChannelsProvider>().preview(pool);
      if (!mounted || generation != _previewGeneration) return;
      final minutes = items.fold<int>(0, (sum, item) => sum + (item.durationMs ?? 0) ~/ 60000);
      final hours = (minutes / 60).toStringAsFixed(minutes < 600 ? 1 : 0);
      final preview = _kind == _ContentKind.shows
          ? t.virtualChannels.previewEpisodes(n: items.length, hours: hours)
          : t.virtualChannels.previewMovies(n: items.length, hours: hours);
      setState(() => _preview = preview);
    } catch (e, st) {
      appLogger.w('Virtual channels: preview failed', error: e, stackTrace: st);
      if (mounted && generation == _previewGeneration) setState(() => _preview = t.virtualChannels.previewFailed);
    }
  }

  Future<void> _editName() async {
    final name = await showTextInputDialog(
      context,
      title: t.virtualChannels.channelName,
      labelText: t.virtualChannels.name,
      initialValue: _name,
    );
    if (name != null) setState(() => _name = name.trim());
  }

  Future<void> _editNumber() async {
    final value = await showTextInputDialog(
      context,
      title: t.virtualChannels.channelNumber,
      labelText: t.virtualChannels.number,
      initialValue: '$_number',
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      validator: (v) => (int.tryParse(v) ?? 0) > 0 ? null : t.virtualChannels.numberInvalid,
    );
    final number = int.tryParse(value ?? '');
    if (number != null) setState(() => _number = number);
  }

  Future<void> _addShows() async {
    final picked = await Navigator.of(
      context,
    ).push<List<MediaItem>>(MaterialPageRoute(builder: (_) => const ShowPickerScreen()));
    if (picked == null) return;
    _update(() {
      for (final show in picked) {
        final serverId = show.serverId;
        if (serverId == null || _shows.any((s) => s.serverId == serverId && s.showId == show.id)) continue;
        _shows.add(ShowSource(serverId: serverId, showId: show.id, title: show.displayTitle));
      }
    });
  }

  /// Open the block at [index], or a new time slot or marathon when [index]
  /// is null.
  Future<void> _editBlock(int? index, {bool marathon = false}) async {
    final result = await Navigator.of(context).push<BlockEditorResult>(
      MaterialPageRoute(
        builder: (_) => BlockEditorScreen(block: index == null ? null : _blocks[index], marathon: marathon),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final block = result.block;
      if (index == null) {
        if (block != null) _blocks.add(block);
      } else if (block == null) {
        _blocks.removeAt(index);
      } else {
        _blocks[index] = block;
      }
    });
  }

  /// Open the settings of the show at [index]: its seasons and episodes, or
  /// removing it.
  Future<void> _editShow(int index) async {
    final result = await Navigator.of(
      context,
    ).push<ShowDetailsResult>(MaterialPageRoute(builder: (_) => ShowDetailsScreen(show: _shows[index])));
    if (result == null || !mounted) return;
    _update(() {
      final show = result.show;
      if (show == null) {
        _shows.removeAt(index);
      } else {
        _shows[index] = show;
      }
    });
  }

  /// Open the show rule at [index], or a new one when [index] is null.
  Future<void> _editShowRule(int? index) async {
    final result = await Navigator.of(context).push<ShowRuleResult>(
      MaterialPageRoute(builder: (_) => ShowRuleScreen(source: index == null ? null : _showRules[index])),
    );
    if (result == null || !mounted) return;
    _update(() {
      final source = result.source;
      if (index == null) {
        if (source != null) _showRules.add(source);
      } else if (source == null) {
        _showRules.removeAt(index);
      } else {
        _showRules[index] = source;
      }
    });
  }

  Future<void> _addCollection() async {
    if (_loadingCollections) return;
    final picked = await chooseCollection(
      context,
      onLoading: (loading) {
        if (mounted) setState(() => _loadingCollections = loading);
      },
    );
    if (picked == null || !mounted) return;
    final duplicate = _collections.any(
      (c) =>
          c.collection.serverId == picked.serverId &&
          c.collection.itemId == picked.itemId &&
          c.collection.isPlaylist == picked.isPlaylist,
    );
    if (!duplicate) _update(() => _collections.add(CollectionPoolSource(picked)));
  }

  Future<void> _addMovies() async {
    final picked = await Navigator.of(
      context,
    ).push<List<MediaItem>>(MaterialPageRoute(builder: (_) => const ShowPickerScreen(movies: true)));
    if (picked == null) return;
    _update(() {
      for (final movie in picked) {
        final serverId = movie.serverId;
        if (serverId == null || _movies.any((m) => m.serverId == serverId && m.movieId == movie.id)) continue;
        final year = movie.year == null ? '' : ' (${movie.year})';
        _movies.add(MovieSource(serverId: serverId, movieId: movie.id, title: '${movie.displayTitle}$year'));
      }
    });
  }

  Future<void> _chooseServers(List<({String id, String name})> servers) async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.servers,
      options: [for (final server in servers) (server.id, server.name)],
      selected: _serverIds.isEmpty ? {for (final server in servers) server.id} : _serverIds,
      multiple: true,
    );
    if (chosen == null) return;
    _update(() {
      _serverIds.clear();
      // Every server (or none) chosen means no restriction, so servers added
      // later are included too.
      if (chosen.length < servers.length) _serverIds.addAll(chosen);
    });
  }

  Future<void> _chooseGenres() async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.genres,
      options: [for (final g in movieGenres) (g, g)],
      selected: _genres,
      multiple: true,
    );
    if (chosen != null) {
      _update(() {
        _genres
          ..clear()
          ..addAll(chosen);
      });
    }
  }

  /// The decade [_yearFrom] to [_yearTo] spans, if they are exactly one.
  int? get _decade =>
      _yearFrom != null && _yearFrom! % 10 == 0 && _yearTo == _yearFrom! + 9 ? _yearFrom : null;

  String get _yearsLabel {
    if (_yearFrom == null && _yearTo == null) return t.virtualChannels.any;
    final decade = _decade;
    if (decade != null) return _decadeLabel(decade);
    if (_yearTo == null) return t.virtualChannels.yearsFrom(year: _yearFrom!);
    if (_yearFrom == null) return t.virtualChannels.yearsTo(year: _yearTo!);
    return '$_yearFrom–$_yearTo';
  }

  Future<void> _chooseDecade() async {
    final custom = _decade == null && (_yearFrom != null || _yearTo != null);
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.decade,
      options: [
        (0, t.virtualChannels.any),
        if (custom) (-1, _yearsLabel),
        for (final d in movieDecades) (d, _decadeLabel(d)),
      ],
      selected: {_decade ?? (custom ? -1 : 0)},
    );
    if (chosen == null || chosen.isEmpty || chosen.first == -1) return;
    final decade = chosen.first;
    _update(() {
      _yearFrom = decade == 0 ? null : decade;
      _yearTo = decade == 0 ? null : decade + 9;
    });
  }

  Future<void> _chooseMinRating() async {
    final chosen = await showChoiceDialog<double>(
      context,
      title: t.virtualChannels.minimumRating,
      options: [
        (0, t.virtualChannels.any),
        for (final r in movieMinRatings) (r, t.virtualChannels.ratingOrHigher(rating: _ratingLabel(r))),
      ],
      selected: {_minRating ?? 0},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _minRating = chosen.first == 0 ? null : chosen.first);
  }

  Future<void> _chooseMaxMinutes() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.longestRuntime,
      options: [(0, t.virtualChannels.any), for (final m in movieMaxMinutes) (m, durationLabel(m))],
      selected: {_maxMinutes ?? 0},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _maxMinutes = chosen.first == 0 ? null : chosen.first);
  }

  Future<void> _chooseExcludedRatings() async {
    final known = {for (final r in movieContentRatings) r.toLowerCase()};
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.leaveOutRatings,
      options: [
        for (final r in movieContentRatings) (r, r),
        for (final r in _excludedRatings)
          if (!known.contains(r.toLowerCase())) (r, r),
      ],
      selected: _excludedRatings,
      multiple: true,
    );
    if (chosen != null) {
      _update(() {
        _excludedRatings
          ..clear()
          ..addAll(chosen);
      });
    }
  }

  Future<void> _chooseOrder() async {
    final chosen = await showChoiceDialog<PoolOrder>(
      context,
      title: t.virtualChannels.order,
      options: [
        (PoolOrder.shuffle, _orderLabel(PoolOrder.shuffle)),
        (PoolOrder.inOrder, _orderLabel(PoolOrder.inOrder)),
        if (_kind == _ContentKind.shows) (PoolOrder.alternateShows, _orderLabel(PoolOrder.alternateShows)),
      ],
      selected: {_order},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _order = chosen.first);
  }

  Future<void> _save() async {
    if (_name.isEmpty) {
      showErrorSnackBar(context, t.virtualChannels.nameFirst);
      return;
    }
    final pool = _pool();
    // A channel of only time slots or marathons is off the air between them.
    if (pool.isEmpty && _blocks.isEmpty) {
      showErrorSnackBar(
        context,
        _kind == _ContentKind.shows ? t.virtualChannels.nothingToPlayShows : t.virtualChannels.nothingToPlay,
      );
      return;
    }
    final provider = context.read<VirtualChannelsProvider>();
    final navigator = Navigator.of(context);
    final existing = widget.channel;
    final channel = existing == null
        ? VirtualChannel(
            id: const Uuid().v4(),
            number: _number,
            name: _name,
            lineup: pool,
            countsTowardHistory: _countsTowardHistory,
            blocks: List.of(_blocks),
          )
        : existing.copyWith(
            number: _number,
            name: _name,
            lineup: pool,
            countsTowardHistory: _countsTowardHistory,
            blocks: List.of(_blocks),
          );
    await provider.save(channel);
    navigator.pop();
  }

  String _serversLabel(List<({String id, String name})> servers) {
    if (_serverIds.isEmpty) return t.virtualChannels.all;
    final names = [
      for (final server in servers)
        if (_serverIds.contains(server.id)) server.name,
    ];
    final missing = _serverIds.length - names.length;
    return [...names, if (missing > 0) t.virtualChannels.serversOffline(n: missing)].join(', ');
  }

  Future<void> _delete() async {
    final channel = widget.channel;
    if (channel == null) return;
    final confirmed = await showDeleteConfirmation(
      context,
      title: t.virtualChannels.deleteChannelTitle(name: channel.name),
      message: t.virtualChannels.deleteChannelMessage,
    );
    if (!confirmed || !mounted) return;
    final navigator = Navigator.of(context);
    await context.read<VirtualChannelsProvider>().remove(channel.id);
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final servers = context.read<VirtualChannelsProvider>().servers();
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? t.virtualChannels.newChannel : t.virtualChannels.editChannel)),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          SettingRow(
            title: t.virtualChannels.name,
            value: _name.isEmpty ? t.virtualChannels.notSet : _name,
            onSelect: _editName,
            autofocus: true,
          ),
          SettingRow(title: t.virtualChannels.channelNumber, value: '$_number', onSelect: _editNumber),
          SettingRow(
            title: t.virtualChannels.plays,
            value: _kind == _ContentKind.shows ? t.virtualChannels.tvShows : t.virtualChannels.movies,
            onSelect: () => _update(
              () => _kind = _kind == _ContentKind.shows ? _ContentKind.movies : _ContentKind.shows,
            ),
          ),
          if (_kind == _ContentKind.shows) ...[
            SectionLabel(t.virtualChannels.shows),
            for (final (index, show) in _shows.indexed)
              SettingRow(
                title: show.title,
                value: episodeFilterSummary(show.episodes),
                icon: Symbols.tune_rounded,
                onSelect: () => _editShow(index),
              ),
            SettingRow(title: t.virtualChannels.addShows, icon: Symbols.add_rounded, onSelect: _addShows),
            for (final (index, rule) in _showRules.indexed)
              SettingRow(
                title: showRuleSummary(rule.rule),
                value: t.virtualChannels.byGenreOrTag,
                icon: Symbols.label_rounded,
                onSelect: () => _editShowRule(index),
              ),
            SettingRow(
              title: t.virtualChannels.addShowsByRule,
              icon: Symbols.add_rounded,
              onSelect: () => _editShowRule(null),
            ),
          ] else ...[
            SectionLabel(t.virtualChannels.pickedMovies),
            for (final movie in _movies)
              SettingRow(
                title: movie.title,
                value: t.virtualChannels.remove,
                icon: Symbols.close_rounded,
                onSelect: () => _update(() => _movies.remove(movie)),
              ),
            SettingRow(title: t.virtualChannels.addMovies, icon: Symbols.add_rounded, onSelect: _addMovies),
            SectionLabel(
              _movies.isEmpty
                  ? t.virtualChannels.moviesMatching
                  : _hasMovieFilters
                  ? t.virtualChannels.alsoMoviesMatching
                  : t.virtualChannels.setFilterHint,
            ),
            SettingRow(
              title: t.virtualChannels.genres,
              value: _genres.isEmpty ? t.virtualChannels.any : (_genres.toList()..sort()).join(', '),
              onSelect: _chooseGenres,
            ),
            SettingRow(title: t.virtualChannels.decade, value: _yearsLabel, onSelect: _chooseDecade),
            SettingRow(
              title: t.virtualChannels.minimumRating,
              value: _minRating == null ? t.virtualChannels.any : '${_ratingLabel(_minRating!)}+',
              onSelect: _chooseMinRating,
            ),
            SettingRow(
              title: t.virtualChannels.longestRuntime,
              value: _maxMinutes == null ? t.virtualChannels.any : durationLabel(_maxMinutes!),
              onSelect: _chooseMaxMinutes,
            ),
            SettingRow(
              title: t.virtualChannels.leaveOutRatings,
              value: _excludedRatings.isEmpty ? t.virtualChannels.none : (_excludedRatings.toList()..sort()).join(', '),
              onSelect: _chooseExcludedRatings,
            ),
            SettingRow(
              title: t.virtualChannels.onlyUnwatched,
              value: _unwatchedOnly ? t.virtualChannels.on : t.virtualChannels.off,
              onSelect: () => _update(() => _unwatchedOnly = !_unwatchedOnly),
            ),
            if (servers.length > 1 || _serverIds.isNotEmpty)
              SettingRow(
                title: t.virtualChannels.servers,
                value: _serversLabel(servers),
                onSelect: () => _chooseServers(servers),
              ),
          ],
          SectionLabel(t.virtualChannels.collectionsAndPlaylists),
          for (final source in _collections)
            SettingRow(
              title: source.collection.title,
              value: t.virtualChannels.remove,
              icon: Symbols.close_rounded,
              onSelect: () => _update(() => _collections.remove(source)),
            ),
          SettingRow(
            title: _loadingCollections ? t.virtualChannels.loadingCollections : t.virtualChannels.addCollection,
            icon: Symbols.add_rounded,
            onSelect: _addCollection,
          ),
          if (_otherSources.isNotEmpty)
            SectionLabel(t.virtualChannels.otherSources(n: _otherSources.length)),
          SectionLabel(t.virtualChannels.playback),
          SettingRow(title: t.virtualChannels.order, value: _orderLabel(_order), onSelect: _chooseOrder),
          SettingRow(
            title: t.virtualChannels.countTowardHistory,
            value: _countsTowardHistory ? t.virtualChannels.on : t.virtualChannels.off,
            onSelect: () => setState(() => _countsTowardHistory = !_countsTowardHistory),
          ),
          SectionLabel(t.virtualChannels.scheduledBlocks),
          for (final (index, block) in _blocks.indexed)
            SettingRow(
              title: block.title,
              value: _blockLabel(block, is24Hour: is24Hour),
              icon: block is MarathonBlock ? Symbols.movie_rounded : Symbols.schedule_rounded,
              onSelect: () => _editBlock(index),
            ),
          SettingRow(title: t.virtualChannels.addTimeSlot, icon: Symbols.add_rounded, onSelect: () => _editBlock(null)),
          SettingRow(
            title: t.virtualChannels.addMarathon,
            icon: Symbols.add_rounded,
            onSelect: () => _editBlock(null, marathon: true),
          ),
          if (_preview != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                _preview!,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: tokens(context).textMuted),
              ),
            ),
          const SizedBox(height: 8),
          SettingRow(
            title: t.virtualChannels.saveChannel,
            icon: Symbols.check_rounded,
            onSelect: _save,
            emphasized: true,
          ),
          if (!_isNew)
            SettingRow(
              title: t.virtualChannels.deleteChannel,
              icon: Symbols.delete_rounded,
              onSelect: _delete,
              destructive: true,
            ),
        ],
      ),
    );
  }
}

/// When [block] airs and what it is, for its row: "Sat · 6:00 AM · 4 h".
String _blockLabel(ChannelBlock block, {required bool is24Hour}) {
  final kind = switch (block) {
    TimeSlotBlock(:final lengthMinutes) => durationLabel(lengthMinutes),
    MarathonBlock() => t.virtualChannels.marathonTag,
  };
  return '${recurrenceLabel(block.recurrence, is24Hour: is24Hour)} · $kind';
}

String _ratingLabel(double rating) => rating == rating.roundToDouble() ? '${rating.toInt()}' : '$rating';

String _decadeLabel(int decade) => decade >= 2000 ? '${decade}s' : "'${(decade % 100).toString().padLeft(2, '0')}s";

String _orderLabel(PoolOrder order) => switch (order) {
  PoolOrder.shuffle => t.virtualChannels.orderShuffle,
  PoolOrder.inOrder => t.virtualChannels.orderInOrder,
  PoolOrder.alternateShows => t.virtualChannels.orderAlternate,
};
