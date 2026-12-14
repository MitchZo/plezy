import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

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
      setState(() => _preview = 'Nothing selected yet');
      return;
    }
    setState(() => _preview = 'Counting…');
    try {
      final items = await context.read<VirtualChannelsProvider>().preview(pool);
      if (!mounted || generation != _previewGeneration) return;
      final minutes = items.fold<int>(0, (sum, item) => sum + (item.durationMs ?? 0) ~/ 60000);
      final noun = _kind == _ContentKind.shows ? 'episodes' : 'movies';
      final hours = (minutes / 60).toStringAsFixed(minutes < 600 ? 1 : 0);
      setState(() => _preview = '${items.length} $noun · $hours h per loop');
    } catch (e, st) {
      appLogger.w('Virtual channels: preview failed', error: e, stackTrace: st);
      if (mounted && generation == _previewGeneration) setState(() => _preview = 'Could not count items');
    }
  }

  Future<void> _editName() async {
    final name = await showTextInputDialog(context, title: 'Channel name', labelText: 'Name', initialValue: _name);
    if (name != null) setState(() => _name = name.trim());
  }

  Future<void> _editNumber() async {
    final value = await showTextInputDialog(
      context,
      title: 'Channel number',
      labelText: 'Number',
      initialValue: '$_number',
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      validator: (v) => (int.tryParse(v) ?? 0) > 0 ? null : 'Enter a number above 0',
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
      title: 'Servers',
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
      title: 'Genres',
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
    if (_yearFrom == null && _yearTo == null) return 'Any';
    final decade = _decade;
    if (decade != null) return _decadeLabel(decade);
    if (_yearTo == null) return '$_yearFrom and later';
    if (_yearFrom == null) return 'Up to $_yearTo';
    return '$_yearFrom–$_yearTo';
  }

  Future<void> _chooseDecade() async {
    final custom = _decade == null && (_yearFrom != null || _yearTo != null);
    final chosen = await showChoiceDialog<int>(
      context,
      title: 'Decade',
      options: [
        (0, 'Any'),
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
      title: 'Minimum rating',
      options: [(0, 'Any'), for (final r in movieMinRatings) (r, '${_ratingLabel(r)} or higher')],
      selected: {_minRating ?? 0},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _minRating = chosen.first == 0 ? null : chosen.first);
  }

  Future<void> _chooseMaxMinutes() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: 'Longest runtime',
      options: [(0, 'Any'), for (final m in movieMaxMinutes) (m, durationLabel(m))],
      selected: {_maxMinutes ?? 0},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _maxMinutes = chosen.first == 0 ? null : chosen.first);
  }

  Future<void> _chooseExcludedRatings() async {
    final known = {for (final r in movieContentRatings) r.toLowerCase()};
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Leave out ratings',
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
      title: 'Order',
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
      showErrorSnackBar(context, 'Give the channel a name first.');
      return;
    }
    final pool = _pool();
    // A channel of only time slots or marathons is off the air between them.
    if (pool.isEmpty && _blocks.isEmpty) {
      showErrorSnackBar(
        context,
        _kind == _ContentKind.shows ? 'Add a show, a time slot or a marathon.' : 'Nothing to play yet.',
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
    if (_serverIds.isEmpty) return 'All';
    final names = [
      for (final server in servers)
        if (_serverIds.contains(server.id)) server.name,
    ];
    final missing = _serverIds.length - names.length;
    return [...names, if (missing > 0) '$missing offline'].join(', ');
  }

  Future<void> _delete() async {
    final channel = widget.channel;
    if (channel == null) return;
    final confirmed = await showDeleteConfirmation(
      context,
      title: 'Delete ${channel.name}?',
      message: 'The channel and its schedule are removed. Your shows and movies are not touched.',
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
      appBar: AppBar(title: Text(_isNew ? 'New channel' : 'Edit channel')),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          SettingRow(title: 'Name', value: _name.isEmpty ? 'Not set' : _name, onSelect: _editName, autofocus: true),
          SettingRow(title: 'Channel number', value: '$_number', onSelect: _editNumber),
          SettingRow(
            title: 'Plays',
            value: _kind == _ContentKind.shows ? 'TV shows' : 'Movies',
            onSelect: () => _update(
              () => _kind = _kind == _ContentKind.shows ? _ContentKind.movies : _ContentKind.shows,
            ),
          ),
          if (_kind == _ContentKind.shows) ...[
            const SectionLabel('Shows'),
            for (final (index, show) in _shows.indexed)
              SettingRow(
                title: show.title,
                value: episodeFilterSummary(show.episodes),
                icon: Symbols.tune_rounded,
                onSelect: () => _editShow(index),
              ),
            SettingRow(title: 'Add shows', icon: Symbols.add_rounded, onSelect: _addShows),
            for (final (index, rule) in _showRules.indexed)
              SettingRow(
                title: showRuleSummary(rule.rule),
                value: 'By genre or tag',
                icon: Symbols.label_rounded,
                onSelect: () => _editShowRule(index),
              ),
            SettingRow(
              title: 'Add shows by genre or tag',
              icon: Symbols.add_rounded,
              onSelect: () => _editShowRule(null),
            ),
          ] else ...[
            const SectionLabel('Picked movies'),
            for (final movie in _movies)
              SettingRow(
                title: movie.title,
                value: 'Remove',
                icon: Symbols.close_rounded,
                onSelect: () => _update(() => _movies.remove(movie)),
              ),
            SettingRow(title: 'Add movies', icon: Symbols.add_rounded, onSelect: _addMovies),
            SectionLabel(
              _movies.isEmpty
                  ? 'Movies matching'
                  : _hasMovieFilters
                  ? 'Also plays movies matching'
                  : 'Set a genre, decade or rating to also play movies matching it',
            ),
            SettingRow(
              title: 'Genres',
              value: _genres.isEmpty ? 'Any' : (_genres.toList()..sort()).join(', '),
              onSelect: _chooseGenres,
            ),
            SettingRow(title: 'Decade', value: _yearsLabel, onSelect: _chooseDecade),
            SettingRow(
              title: 'Minimum rating',
              value: _minRating == null ? 'Any' : '${_ratingLabel(_minRating!)}+',
              onSelect: _chooseMinRating,
            ),
            SettingRow(
              title: 'Longest runtime',
              value: _maxMinutes == null ? 'Any' : durationLabel(_maxMinutes!),
              onSelect: _chooseMaxMinutes,
            ),
            SettingRow(
              title: 'Leave out ratings',
              value: _excludedRatings.isEmpty ? 'None' : (_excludedRatings.toList()..sort()).join(', '),
              onSelect: _chooseExcludedRatings,
            ),
            SettingRow(
              title: 'Only unwatched',
              value: _unwatchedOnly ? 'On' : 'Off',
              onSelect: () => _update(() => _unwatchedOnly = !_unwatchedOnly),
            ),
            if (servers.length > 1 || _serverIds.isNotEmpty)
              SettingRow(
                title: 'Servers',
                value: _serversLabel(servers),
                onSelect: () => _chooseServers(servers),
              ),
          ],
          if (_otherSources.isNotEmpty)
            SectionLabel('Also plays ${_otherSources.length} other source(s) not editable here yet'),
          const SectionLabel('Playback'),
          SettingRow(title: 'Order', value: _orderLabel(_order), onSelect: _chooseOrder),
          SettingRow(
            title: 'Count toward watch history',
            value: _countsTowardHistory ? 'On' : 'Off',
            onSelect: () => setState(() => _countsTowardHistory = !_countsTowardHistory),
          ),
          const SectionLabel('Scheduled blocks · the lineup pauses while one airs'),
          for (final (index, block) in _blocks.indexed)
            SettingRow(
              title: block.title,
              value: recurrenceLabel(block.recurrence, is24Hour: is24Hour) +
                  switch (block) {
                    TimeSlotBlock(:final lengthMinutes) => ' · ${durationLabel(lengthMinutes)}',
                    MarathonBlock() => ' · marathon',
                  },
              icon: block is MarathonBlock ? Symbols.movie_rounded : Symbols.schedule_rounded,
              onSelect: () => _editBlock(index),
            ),
          SettingRow(title: 'Add a time slot', icon: Symbols.add_rounded, onSelect: () => _editBlock(null)),
          SettingRow(
            title: 'Add a marathon',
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
          SettingRow(title: 'Save channel', icon: Symbols.check_rounded, onSelect: _save, emphasized: true),
          if (!_isNew)
            SettingRow(title: 'Delete channel', icon: Symbols.delete_rounded, onSelect: _delete, destructive: true),
        ],
      ),
    );
  }
}

String _ratingLabel(double rating) => rating == rating.roundToDouble() ? '${rating.toInt()}' : '$rating';

String _decadeLabel(int decade) => decade >= 2000 ? '${decade}s' : "'${(decade % 100).toString().padLeft(2, '0')}s";

String _orderLabel(PoolOrder order) => switch (order) {
  PoolOrder.shuffle => 'Shuffle (every item once before repeats)',
  PoolOrder.inOrder => 'In order',
  PoolOrder.alternateShows => 'Shows take turns',
};
