import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/formatters.dart';
import '../../utils/snackbar_helper.dart';
import '../../utils/video_player_navigation.dart';
import '../block_overlaps.dart';
import '../block_times.dart';
import '../break_preview.dart';
import '../channel_playback_controller.dart';
import '../channel_schedule.dart';
import '../commercial_breaks.dart' show breakServiceBase;
import '../program_title.dart';
import '../seasons.dart';
import '../virtual_channel.dart';
import '../virtual_channel_service.dart' show ChannelRun;
import '../virtual_channel_store.dart';
import '../virtual_channels_provider.dart';
import 'block_editor_screen.dart';
import 'bug_picker_screen.dart';
import 'collection_choice.dart';
import 'editor_widgets.dart';
import 'library_browser_screen.dart';
import 'lineup_screen.dart';
import 'match_review_screen.dart';
import 'season_screen.dart';
import 'show_details_screen.dart';
import 'show_rule_screen.dart';
import 'week_schedule.dart';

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

/// The orders a channel of [kind] offers, first the default.
List<PoolOrder> ordersFor(ChannelKind kind) => switch (kind) {
  ChannelKind.oneShow => const [PoolOrder.inOrder, PoolOrder.shuffle],
  ChannelKind.shows => const [PoolOrder.shuffle, PoolOrder.inOrder, PoolOrder.alternateShows],
  ChannelKind.movieFilters => const [PoolOrder.shuffle, PoolOrder.inOrder, PoolOrder.releaseDate],
  ChannelKind.pickedMovies => const [PoolOrder.shuffle, PoolOrder.inOrder, PoolOrder.releaseDate],
  ChannelKind.seasonal => const [PoolOrder.shuffle, PoolOrder.releaseDate],
};

/// The kinds the editor offers, in the order shown.
const editorKinds = [
  ChannelKind.oneShow,
  ChannelKind.shows,
  ChannelKind.movieFilters,
  ChannelKind.pickedMovies,
  ChannelKind.seasonal,
];

/// Creates or edits a virtual channel on one page: what kind of channel it
/// is, what plays, in what order, special programming, and its name and
/// number. A panel beside the form says what the channel will do and what
/// would be on if you tuned in now. Back with unsaved changes asks first.
class ChannelEditorScreen extends StatefulWidget {
  const ChannelEditorScreen({super.key, this.channel});

  /// The channel to edit, or null for a new one.
  final VirtualChannel? channel;

  @override
  State<ChannelEditorScreen> createState() => _ChannelEditorScreenState();
}

class _ChannelEditorScreenState extends State<ChannelEditorScreen> {
  late final String _id;
  ChannelKind? _kind;
  String _name = '';

  /// Whether the viewer typed a name; until then it follows what plays.
  bool _nameEdited = false;
  late int _number;

  final List<ShowSource> _shows = [];
  final List<ShowRuleSource> _showRules = [];
  final List<CollectionPoolSource> _collections = [];
  bool _loadingCollections = false;
  final List<MovieSource> _movies = [];

  /// Whole genres or decades of movies, added from the library browser.
  final List<MovieRuleSource> _movieRules = [];

  final Set<String> _genres = {};
  int? _yearFrom;
  int? _yearTo;

  /// [MovieRule.decades]: set only when the chosen decades skip one.
  List<int> _decadeGaps = const [];
  double? _minRating;
  int? _maxMinutes;
  bool _unwatchedOnly = false;
  final Set<String> _excludedRatings = {};
  final Set<String> _serverIds = {};

  PoolOrder _order = PoolOrder.shuffle;

  /// Movies, episodes and whole shows taken off the channel by hand.
  List<String> _leftOut = const [];
  List<String> _leftOutShows = const [];
  final List<ChannelBlock> _blocks = [];

  /// A seasonal channel's seasons and holidays.
  late SeasonalPlan _seasonal;

  /// A show channel's holiday episodes.
  HolidayEpisodes _holiday = const HolidayEpisodes();

  /// The logo in a corner while it plays; null for Ztv's own.
  ChannelBug? _bug;

  /// When programs start, and the clips that fill the breaks between them.
  ProgramStarts _programStarts = ProgramStarts.continuous;
  BreakClipSource? _breakClips;

  /// Commercial breaks inside episodes, and the break service's address.
  bool _commercialBreaks = false;
  String? _breakService;
  bool _loadingBreakFiller = false;
  bool _previewingBreak = false;

  /// Each season's and holiday's items, by id, once counted.
  Map<String, List<MediaItem>>? _seasonItems;

  /// A show channel's holiday episodes by holiday, ignoring left-out ones.
  Map<String, List<MediaItem>>? _holidayFound;

  /// Sources this editor cannot show (e.g. a second movie rule); kept.
  final List<PoolSource> _otherSources = [];

  /// The channel as it was when the editor opened, to spot unsaved changes.
  late final String _initialJson;

  /// Set when the viewer chose to leave without saving.
  bool _leaving = false;

  String? _preview;
  List<(ScheduledProgram, MediaItem)> _upcoming = const [];
  int _previewGeneration = 0;
  Timer? _previewDebounce;

  bool get _isNew => widget.channel == null;

  @override
  void initState() {
    super.initState();
    final provider = context.read<VirtualChannelsProvider>();
    final channel = widget.channel;
    _id = channel?.id ?? const Uuid().v4();
    _number = channel?.number ?? nextFreeChannelNumber(provider.channels);
    _seasonal = channel?.seasonal ?? SeasonalPlan(entries: suggestedSeasons());
    _holiday = channel?.holidayEpisodes ?? const HolidayEpisodes();
    _bug = channel?.bug;
    _programStarts = channel?.programStarts ?? ProgramStarts.continuous;
    _breakClips = channel?.breakClips;
    _commercialBreaks = channel?.commercialBreaks ?? false;
    _breakService = channel?.breakService;
    if (channel != null) {
      _kind = channel.effectiveKind;
      _name = channel.name;
      _nameEdited = true;
      _order = channel.lineup.order;
      _leftOut = channel.lineup.leftOut;
      _leftOutShows = channel.lineup.leftOutShows;
      _blocks.addAll(channel.blocks);
      var hasMovieRule = false;
      for (final source in channel.lineup.sources) {
        switch (source) {
          case final ShowSource show:
            _shows.add(show);
          case final ShowRuleSource rule:
            _showRules.add(rule);
          case final CollectionPoolSource collection:
            _collections.add(collection);
          case final MovieSource movie:
            _movies.add(movie);
          case final MovieRuleSource rule when _kind == ChannelKind.pickedMovies:
            _movieRules.add(rule);
          case MovieRuleSource(:final rule) when !hasMovieRule:
            hasMovieRule = true;
            _genres.addAll(rule.genres);
            _yearFrom = rule.yearFrom;
            _yearTo = rule.yearTo;
            _decadeGaps = rule.decades;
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
    _initialJson = _draftJson();
    _schedulePreview();
    unawaited(_countBlockLengths());
  }

  /// How long each special programming block airs, by block id, for the
  /// week strip and overlap warnings (a marathon's movies are counted).
  Map<String, Duration> _blockLengths = const {};

  Future<void> _countBlockLengths() async {
    if (_blocks.isEmpty) return;
    try {
      final lengths = await context.read<VirtualChannelsProvider>().blockLengths(List.of(_blocks));
      if (mounted) setState(() => _blockLengths = lengths);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not work out block lengths', error: e, stackTrace: st);
    }
  }

  Future<void> _openWeekSchedule() async {
    final result = await showWeekSchedule(
      context,
      channelName: _effectiveName.isEmpty ? t.virtualChannels.newChannel : _effectiveName,
      blocks: _blocks,
    );
    if (result == null || !mounted) return;
    _update(() {
      _blocks
        ..clear()
        ..addAll(result);
    });
    unawaited(_countBlockLengths());
  }

  @override
  void dispose() {
    _previewDebounce?.cancel();
    _revision.dispose();
    super.dispose();
  }

  // --- The channel being built ---------------------------------------------

  /// Whether a filter that chooses movies is set: genre, years or minimum
  /// rating. The others only narrow what those choose.
  bool get _hasMovieFilters => _genres.isNotEmpty || _yearFrom != null || _yearTo != null || _minRating != null;

  MovieRule get _movieRule => MovieRule(
    genres: _genres.toList()..sort(),
    yearFrom: _yearFrom,
    yearTo: _yearTo,
    decades: _decadeGaps,
    minRating: _minRating,
    maxDurationMinutes: _maxMinutes,
    unwatchedOnly: _unwatchedOnly,
    excludedContentRatings: _excludedRatings.toList()..sort(),
    serverIds: _serverIds.toList()..sort(),
  );

  ContentPool _pool() {
    final kind = _kind;
    if (kind == null) return const ContentPool();
    final sources = <PoolSource>[
      ...switch (kind) {
        ChannelKind.oneShow => [?_shows.firstOrNull],
        ChannelKind.shows => [..._shows, ..._showRules, ..._collections],
        // Without a choosing filter, picks play alone; with no picks either,
        // every movie (narrowed by the other filters).
        ChannelKind.movieFilters => [
          ..._movies,
          ..._collections,
          if (_hasMovieFilters || (_movies.isEmpty && _collections.isEmpty)) MovieRuleSource(_movieRule),
        ],
        ChannelKind.pickedMovies => [..._movies, ..._movieRules, ..._collections],
        // A seasonal channel plays its seasons; its own lineup stays empty.
        ChannelKind.seasonal => const <PoolSource>[],
      },
      ..._otherSources,
    ];
    final orders = ordersFor(kind);
    return ContentPool(
      sources: sources,
      order: orders.contains(_order) ? _order : orders.first,
      leftOut: _leftOut,
      leftOutShows: _leftOutShows,
    );
  }

  String get _suggestedName {
    switch (_kind) {
      case ChannelKind.oneShow:
        return _shows.firstOrNull?.title ?? '';
      case ChannelKind.shows:
        if (_shows.length == 1 && _showRules.isEmpty) return _shows.single.title;
        if (_shows.isEmpty && _showRules.length == 1) return showRuleSummary(_showRules.single.rule);
        if (_shows.isEmpty && _showRules.isEmpty && _collections.length == 1) {
          return _collections.single.collection.title;
        }
        return _shows.isEmpty && _showRules.isEmpty ? '' : t.virtualChannels.kindShows;
      case ChannelKind.movieFilters:
        final decades = _decades;
        final parts = [if (decades.isNotEmpty) _decadesLabel(decades, ' & '), ...(_genres.toList()..sort())];
        return parts.isEmpty ? t.virtualChannels.movies : parts.join(' ');
      case ChannelKind.pickedMovies:
        if (_movies.isEmpty && _collections.isEmpty && _movieRules.length == 1) {
          return movieRuleSummary(_movieRules.single.rule);
        }
        return _collections.firstOrNull?.collection.title ?? _movies.firstOrNull?.title ?? '';
      case ChannelKind.seasonal:
        return t.virtualChannels.kindSeasonal;
      case null:
        return '';
    }
  }

  String get _effectiveName => _nameEdited ? _name : _suggestedName;

  VirtualChannel _draft() => VirtualChannel(
    id: _id,
    hiddenPrograms: widget.channel?.hiddenPrograms ?? const {},
    skippedAirings: widget.channel?.skippedAirings ?? const {},
    number: _number,
    name: _effectiveName,
    lineup: _pool(),
    kind: _kind,
    blocks: List.of(_blocks),
    seasonal: _kind == ChannelKind.seasonal ? _seasonal : null,
    holidayEpisodes: _hasHolidayEpisodes ? _holiday : const HolidayEpisodes(),
    bug: _bug,
    // Movie channels run back to back; stale break settings are dropped.
    programStarts: _offersBreaks ? _programStarts : ProgramStarts.continuous,
    breakClips: _offersBreaks ? _breakClips : null,
    commercialBreaks: _offersBreaks && _commercialBreaks,
    breakService: _breakService,
  );

  /// Whether this kind of channel can start programs on a grid, with breaks.
  bool get _offersBreaks {
    final kind = _kind;
    return kind != null && VirtualChannel.offersBreaks(kind);
  }

  /// Whether this kind of channel offers holiday episodes.
  bool get _hasHolidayEpisodes => _kind == ChannelKind.oneShow || _kind == ChannelKind.shows;

  String _draftJson() => jsonEncode(_draft().toJson());

  bool get _dirty => !_leaving && _draftJson() != _initialJson;

  void _update(VoidCallback change) {
    setState(change);
    _schedulePreview();
  }

  // --- Preview -------------------------------------------------------------

  void _schedulePreview() {
    _previewDebounce?.cancel();
    _previewDebounce = Timer(const Duration(milliseconds: 450), () => unawaited(_loadPreview()));
  }

  Future<void> _loadPreview() async {
    final pool = _pool();
    final generation = ++_previewGeneration;
    final seasonal = _kind == ChannelKind.seasonal;
    if (pool.isEmpty && _blocks.isEmpty && !seasonal) {
      setState(() {
        _preview = _kind == null ? null : t.virtualChannels.previewNothing;
        _upcoming = const [];
      });
      return;
    }
    setState(() => _preview = t.virtualChannels.previewCounting);
    final provider = context.read<VirtualChannelsProvider>();
    try {
      if (seasonal) {
        final byId = await provider.seasonPreview(_seasonal);
        if (!mounted || generation != _previewGeneration) return;
        final current = seasonOn(_seasonal, DateTime.now());
        setState(() {
          _seasonItems = byId;
          _preview = current == null ? null : t.virtualChannels.seasonItemsNow(n: byId[current.id]?.length ?? 0);
        });
      } else {
        final items = pool.isEmpty ? const <MediaItem>[] : await provider.preview(pool);
        if (!mounted || generation != _previewGeneration) return;
        final minutes = items.fold<int>(0, (sum, item) => sum + (item.durationMs ?? 0) ~/ 60000);
        final hours = (minutes / 60).toStringAsFixed(minutes < 600 ? 1 : 0);
        final movies = _kind == ChannelKind.movieFilters || _kind == ChannelKind.pickedMovies;
        setState(() {
          _preview = movies
              ? t.virtualChannels.previewMovies(n: items.length, hours: hours)
              : t.virtualChannels.previewEpisodes(n: items.length, hours: hours);
        });
        if (_hasHolidayEpisodes && _holiday.enabled) {
          final found = await provider.holidayEpisodesPreview(
            pool,
            _holiday.copyWith(excluded: const [], excludedShows: const []),
          );
          if (!mounted || generation != _previewGeneration) return;
          setState(() => _holidayFound = found);
        }
      }
      final now = DateTime.now();
      final until = now.add(const Duration(hours: 6));
      final run = await provider.previewSchedule(_draft(), until: until);
      if (!mounted || generation != _previewGeneration || run == null) return;
      setState(() => _upcoming = run.guide(now, until).take(3).toList());
    } catch (e, st) {
      appLogger.w('Virtual channels: preview failed', error: e, stackTrace: st);
      if (mounted && generation == _previewGeneration) setState(() => _preview = t.virtualChannels.previewFailed);
    }
  }

  /// One sentence on what the channel does.
  String _summary() {
    final vc = t.virtualChannels;
    final kind = _kind;
    if (kind == null) return vc.pickKindPanel;
    if (kind == ChannelKind.seasonal) {
      final current = seasonOn(_seasonal, DateTime.now());
      final sentence = current == null
          ? vc.seasonalNothingNow
          : vc.seasonalNow(name: current.name, date: monthDayLabel(current.toMonth, current.toDay));
      return _blocks.isEmpty ? sentence : '$sentence ${vc.summaryBlocks(n: _blocks.length)}';
    }
    final parts = _whatPlaysParts(kind);
    final order = switch (_pool().order) {
      PoolOrder.shuffle => vc.phraseShuffle,
      PoolOrder.inOrder => vc.phraseInOrder,
      PoolOrder.alternateShows => vc.phraseAlternate,
      PoolOrder.releaseDate => vc.phraseRelease,
    };
    final sentence = [
      vc.summaryPlays(parts: parts.isEmpty ? vc.nothingYet : parts.join(', '), order: order),
      if (_hasHolidayEpisodes && _holiday.enabled) vc.holidayEpisodesSummary,
      if (_blocks.isNotEmpty) vc.summaryBlocks(n: _blocks.length),
    ];
    return sentence.join(' ');
  }

  /// What plays, as short phrases: "3 picked shows", "every show that is
  /// Comedy", "2 collections".
  List<String> _whatPlaysParts(ChannelKind kind) {
    final vc = t.virtualChannels;
    final parts = <String>[];
    switch (kind) {
      case ChannelKind.oneShow:
        final show = _shows.firstOrNull;
        if (show != null) parts.add('${show.title} (${episodeFilterSummary(show.episodes)})');
      case ChannelKind.shows:
        if (_shows.isNotEmpty) parts.add(vc.pickedShowsCount(n: _shows.length));
        for (final rule in _showRules) {
          parts.add(vc.everyShowThatIs(rule: showRuleSummary(rule.rule)));
        }
      case ChannelKind.movieFilters:
        if (_hasMovieFilters || (_movies.isEmpty && _collections.isEmpty)) {
          parts.add(_hasMovieFilters ? vc.moviesThatAreSummary(filters: _filtersSummary()) : vc.everyMovie);
        }
        if (_movies.isNotEmpty) parts.add(vc.pickedMoviesCount(n: _movies.length));
      case ChannelKind.pickedMovies:
        if (_movies.isNotEmpty) parts.add(vc.pickedMoviesCount(n: _movies.length));
        for (final rule in _movieRules) {
          parts.add(vc.everyMovieThatIs(rule: movieRuleSummary(rule.rule)));
        }
      case ChannelKind.seasonal:
        break;
    }
    if (kind != ChannelKind.oneShow && _collections.isNotEmpty) parts.add(vc.collectionsCount(n: _collections.length));
    return parts;
  }

  String _whatPlaysSummary(ChannelKind kind) {
    final vc = t.virtualChannels;
    if (kind == ChannelKind.seasonal) return vc.seasonEntriesCount(n: _seasonal.entries.length);
    final parts = _whatPlaysParts(kind);
    return parts.isEmpty ? vc.nothingYet : parts.join(' · ');
  }

  // --- Section pages ---------------------------------------------------------

  /// Bumped on every change, so an open section page shows it.
  final _revision = ValueNotifier(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _revision.value++;
  }

  /// Open one part of the channel on its own page. Its rows act on this
  /// editor and the page follows every change; Back returns here.
  Future<void> _openSection(String title, List<Widget> Function() rows) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _SectionPage(title: title, revision: _revision, rows: rows),
    ),
  );

  Future<void> _openLineup() async {
    final choices = await showLineup(context, _pool());
    if (choices == null || !mounted) return;
    _update(() {
      _leftOut = choices.leftOut;
      _leftOutShows = choices.leftOutShows;
    });
  }

  List<Widget> _howItPlays(ChannelKind kind) {
    final vc = t.virtualChannels;
    return [
      _Caption(vc.noHistoryNote),
      if (!VirtualChannel.offersBreaks(kind)) _Caption(vc.moviesRunBackToBack),
      for (final order in ordersFor(kind))
        SettingRow(
          title: _orderLabel(order),
          subtitle: _orderHint(order, kind),
          icon: _pool().order == order
              ? Symbols.radio_button_checked_rounded
              : Symbols.radio_button_unchecked_rounded,
          autofocus: _pool().order == order,
          onSelect: () {
            _update(() => _order = order);
            // One press: choosing is done.
            unawaited(Navigator.of(context).maybePop());
          },
        ),
    ];
  }

  String _programStartsLabel(ProgramStarts starts) => switch (starts) {
    ProgramStarts.continuous => t.virtualChannels.startsContinuous,
    ProgramStarts.halfHour => t.virtualChannels.startsHalfHour,
    ProgramStarts.hourly => t.virtualChannels.startsHourly,
  };

  List<Widget> _breakRows() {
    final vc = t.virtualChannels;
    final onGrid = _programStarts != ProgramStarts.continuous;
    return [
      _Caption(vc.programStartsHint),
      for (final starts in ProgramStarts.values)
        SettingRow(
          title: _programStartsLabel(starts),
          icon: _programStarts == starts
              ? Symbols.radio_button_checked_rounded
              : Symbols.radio_button_unchecked_rounded,
          autofocus: _programStarts == starts,
          onSelect: () => _update(() => _programStarts = starts),
        ),
      const SizedBox(height: 16),
      _Caption(onGrid ? vc.breakClipsHint : vc.breakClipsOnlyOnGrid),
      SettingRow(
        title: vc.breakClipsCollection,
        value: _loadingBreakFiller
            ? vc.loading
            : switch (_breakClips) {
                PlexBreakClips(:final collection) => collection.title,
                _ => null,
              },
        icon: _breakClips is PlexBreakClips
            ? Symbols.radio_button_checked_rounded
            : Symbols.radio_button_unchecked_rounded,
        onSelect: () => unawaited(_chooseBreakFiller()),
      ),
      SettingRow(
        title: vc.breakClipsArchive,
        subtitle: _breakServiceBase == null ? vc.breakServiceNeeded : vc.breakClipsArchiveHint,
        icon: _breakClips is ArchiveBreakClips
            ? Symbols.radio_button_checked_rounded
            : Symbols.radio_button_unchecked_rounded,
        onSelect: () => unawaited(_chooseArchiveClips()),
      ),
      if (_breakClips case ArchiveBreakClips(:final match, :final categories))
        SettingRow(
          title: vc.archiveClipMatch,
          value: switch (match) {
            ArchiveClipMatch.channel => vc.archiveClipMatchChannel,
            ArchiveClipMatch.any => vc.archiveClipMatchAny,
            ArchiveClipMatch.categories => categories.isEmpty ? vc.archiveClipMatchAny : categories.join(', '),
          },
          subtitle: vc.archiveClipMatchHint,
          onSelect: () => unawaited(_chooseArchiveClipMatch()),
        ),
      SettingRow(
        title: vc.breakClipsNone,
        icon: _breakClips == null ? Symbols.radio_button_checked_rounded : Symbols.radio_button_unchecked_rounded,
        onSelect: () => _update(() => _breakClips = null),
      ),
      const SizedBox(height: 16),
      SettingRow(
        title: vc.commercialBreaks,
        value: _commercialBreaks ? vc.on : vc.off,
        subtitle: _commercialBreaks && _breakServiceBase == null ? vc.breakServiceNeeded : vc.commercialBreaksHint,
        icon: Symbols.content_cut_rounded,
        onSelect: () => unawaited(_toggleCommercialBreaks()),
      ),
      SettingRow(
        title: vc.breakService,
        value: _breakService?.trim().isNotEmpty == true ? _breakService!.trim() : vc.notSet,
        subtitle: vc.breakServiceHint,
        icon: Symbols.lan_rounded,
        onSelect: () => unawaited(_editBreakService()),
      ),
      const SizedBox(height: 16),
      SettingRow(
        title: vc.previewBreak,
        value: _previewingBreak ? vc.loading : null,
        subtitle: vc.previewBreakHint,
        icon: Symbols.play_circle_rounded,
        onSelect: () => unawaited(_previewBreak()),
      ),
    ];
  }

  Future<void> _chooseBreakFiller() async {
    if (_loadingBreakFiller) return;
    final picked = await chooseCollection(
      context,
      current: switch (_breakClips) {
        PlexBreakClips(:final collection) => collection,
        _ => null,
      },
      onLoading: (loading) {
        if (mounted) setState(() => _loadingBreakFiller = loading);
      },
    );
    if (picked == null || !mounted) return;
    _update(() => _breakClips = PlexBreakClips(picked));
  }

  Uri? get _breakServiceBase => breakServiceBase(_breakService);

  /// Makes sure the break service's address is set, without asking when
  /// there is one to suggest (the service runs beside the Plex server). Only
  /// with nothing to suggest is the viewer asked to type it. True when set.
  Future<bool> _ensureBreakService() async {
    if (_breakServiceBase != null) return true;
    final suggested = context.read<VirtualChannelsProvider>().suggestedBreakService();
    if (breakServiceBase(suggested) == null) return _editBreakService();
    _update(() => _breakService = suggested);
    return true;
  }

  /// Archive clips need the break service.
  Future<void> _chooseArchiveClips() async {
    if (!await _ensureBreakService()) return;
    if (mounted && _breakClips is! ArchiveBreakClips) _update(() => _breakClips = const ArchiveBreakClips());
  }

  /// Which Archive clips the channel airs: the ones that suit it, any, or
  /// categories picked from those the break service has.
  Future<void> _chooseArchiveClipMatch() async {
    final vc = t.virtualChannels;
    final current = _breakClips;
    if (current is! ArchiveBreakClips) return;
    final picked = await showChoiceDialog<ArchiveClipMatch>(
      context,
      title: vc.archiveClipMatch,
      options: [
        (ArchiveClipMatch.channel, vc.archiveClipMatchChannel),
        (ArchiveClipMatch.any, vc.archiveClipMatchAny),
        (ArchiveClipMatch.categories, vc.archiveClipMatchCategories),
      ],
      selected: {current.match},
    );
    final match = picked?.firstOrNull;
    if (match == null || !mounted) return;
    if (match != ArchiveClipMatch.categories) {
      _update(() => _breakClips = ArchiveBreakClips(match: match));
      return;
    }
    // Every category the service's clips carry, whatever this channel airs.
    final clips = await context.read<VirtualChannelsProvider>().breakClips(
      _draft().copyWith(breakClips: const ArchiveBreakClips(match: ArchiveClipMatch.any)),
    );
    if (!mounted) return;
    final all = {...current.categories, for (final clip in clips) ...?clip.genres}.toList()..sort();
    if (all.isEmpty) {
      showAppSnackBar(context, vc.archiveClipNoCategories);
      return;
    }
    final categories = await showChoiceDialog<String>(
      context,
      title: vc.archiveClipMatchCategories,
      options: [for (final c in all) (c, c)],
      selected: current.categories.toSet(),
      multiple: true,
    );
    if (categories == null || !mounted) return;
    _update(
      () => _breakClips = categories.isEmpty
          ? const ArchiveBreakClips(match: ArchiveClipMatch.any)
          : ArchiveBreakClips(match: ArchiveClipMatch.categories, categories: categories.toList()..sort()),
    );
  }

  /// Commercial breaks need the break service; nothing is fetched until
  /// they are on.
  Future<void> _toggleCommercialBreaks() async {
    if (_commercialBreaks) {
      _update(() => _commercialBreaks = false);
      return;
    }
    if (!await _ensureBreakService()) return;
    if (mounted) _update(() => _commercialBreaks = true);
  }

  /// Edit the break service's address, suggesting one when none is set.
  /// True when a valid address is set afterwards.
  Future<bool> _editBreakService() async {
    final vc = t.virtualChannels;
    final current = _breakService?.trim() ?? '';
    final suggested = current.isNotEmpty ? current : context.read<VirtualChannelsProvider>().suggestedBreakService();
    final value = await showTextInputDialog(
      context,
      title: vc.breakService,
      labelText: vc.breakService,
      initialValue: suggested ?? 'http://',
      keyboardType: TextInputType.url,
      validator: (v) => v.trim().isEmpty || breakServiceBase(v) != null ? null : vc.breakServiceInvalid,
    );
    if (value == null || !mounted) return _breakServiceBase != null;
    final trimmed = value.trim();
    _update(() => _breakService = trimmed.isEmpty ? null : trimmed);
    return _breakServiceBase != null;
  }

  /// Play a short break the way this channel (as edited, unsaved) would air
  /// one, then its next program for a moment; the player closes by itself.
  /// Nothing is saved.
  Future<void> _previewBreak() async {
    if (_previewingBreak) return;
    final provider = context.read<VirtualChannelsProvider>();
    final draft = _draft();
    setState(() => _previewingBreak = true);
    ChannelTuneTarget? target;
    try {
      final now = DateTime.now();
      final run = await provider.previewSchedule(draft, until: now.add(const Duration(hours: 3)));
      final next = run == null ? null : _nextProgram(run, now);
      if (next != null) {
        final clips = await provider.breakClips(draft);
        target = BreakPreviewController.start(
          channel: draft,
          next: next,
          clips: clips,
          keepDisplayMode: provider.keepDisplayMode,
        );
      }
    } catch (e, st) {
      appLogger.w('Virtual channels: could not prepare a break preview', error: e, stackTrace: st);
    } finally {
      if (mounted) setState(() => _previewingBreak = false);
    }
    if (!mounted) return;
    if (target == null) {
      showErrorSnackBar(context, t.virtualChannels.previewBreakNothing);
      return;
    }
    await navigateToVideoPlayer(
      context,
      metadata: target.item,
      resolveWatchState: false,
      initialPosition: target.offset,
      explicitStartPolicy: true,
      channel: target.controller,
    );
  }

  /// The program [run] airs next after [now] (or, failing that, the one on).
  static MediaItem? _nextProgram(ChannelRun run, DateTime now) {
    for (final program in run.run.programs) {
      if (!program.isFiller && program.start.isAfter(now)) {
        if (run.itemFor(program) case final item?) return item;
      }
    }
    final onAir = run.run.programAt(now);
    return onAir == null || onAir.isFiller ? null : run.itemFor(onAir);
  }

  List<Widget> _specialRows(IconData add) {
    final vc = t.virtualChannels;
    final overlaps = _blocks.isEmpty ? const <BlockOverlap>[] : overlapsOf(_blocks, _blockLengths);
    return [
      _Caption(vc.specialHint),
      if (_blocks.isNotEmpty) ...[
        WeekScheduleRow(blocks: _blocks, lengths: _blockLengths, overlaps: overlaps, onSelect: _openWeekSchedule),
        if (overlaps.isNotEmpty) OverlapRow(overlaps: overlaps, onSelect: _openWeekSchedule),
      ],
      SettingRow(title: vc.addTimeSlot, icon: add, onSelect: () => _editBlock(null)),
      SettingRow(title: vc.addMarathon, icon: add, onSelect: () => _editBlock(null, marathon: true)),
    ];
  }

  String _filtersSummary() => [
    if (_genres.isNotEmpty) (_genres.toList()..sort()).join(' ${t.virtualChannels.or} '),
    if (_yearFrom != null || _yearTo != null) _yearsLabel,
    if (_minRating != null) t.virtualChannels.ratingOrHigher(rating: _ratingLabel(_minRating!)),
  ].join(', ');

  // --- Choices -------------------------------------------------------------

  void _chooseKind(ChannelKind kind) {
    _update(() {
      _kind = kind;
      final orders = ordersFor(kind);
      if (!orders.contains(_order) || kind == ChannelKind.oneShow) _order = orders.first;
    });
    // Straight to the library: a new channel of shows or movies starts by
    // choosing what plays.
    if (kind == ChannelKind.oneShow && _shows.isEmpty) unawaited(_pickOneShow());
    if (kind == ChannelKind.shows && _shows.isEmpty && _showRules.isEmpty && _collections.isEmpty) {
      unawaited(_addShows());
    }
    if (kind == ChannelKind.pickedMovies && _movies.isEmpty && _movieRules.isEmpty) unawaited(_addMovies());
  }

  Future<void> _changeKind() async {
    final chosen = await showChoiceDialog<ChannelKind>(
      context,
      title: t.virtualChannels.kindTitle,
      options: [for (final kind in editorKinds) (kind, _kindTitle(kind))],
      selected: {?_kind},
    );
    if (chosen != null && chosen.isNotEmpty && chosen.first != _kind) _chooseKind(chosen.first);
  }

  Future<void> _editName() async {
    final name = await showTextInputDialog(
      context,
      title: t.virtualChannels.channelName,
      labelText: t.virtualChannels.name,
      initialValue: _effectiveName,
    );
    if (name == null) return;
    setState(() {
      _name = name.trim();
      // Clearing the name goes back to naming it from what plays.
      _nameEdited = _name.isNotEmpty;
    });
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

  Future<LibraryBrowserResult?> _browse({bool movies = false, bool single = false}) =>
      Navigator.of(context).push<LibraryBrowserResult>(
        MaterialPageRoute(builder: (_) => LibraryBrowserScreen(movies: movies, single: single)),
      );

  Future<void> _pickOneShow() async {
    final picked = await _browse(single: true);
    final show = picked?.titles.firstOrNull?.item;
    final serverId = show?.serverId;
    if (show == null || serverId == null || !mounted) return;
    _update(() {
      _shows
        ..clear()
        ..add(ShowSource(serverId: serverId, showId: show.id, title: show.displayTitle));
    });
  }

  Future<void> _addShows() async {
    final picked = await _browse();
    if (picked == null || !mounted) return;
    _update(() {
      for (final (:item, :episodes) in picked.titles) {
        final serverId = item.serverId;
        if (serverId == null || _shows.any((s) => s.serverId == serverId && s.showId == item.id)) continue;
        _shows.add(
          ShowSource(
            serverId: serverId,
            showId: item.id,
            title: item.displayTitle,
            episodes: episodes ?? const EpisodeFilter(),
          ),
        );
      }
      for (final rule in picked.showRules) {
        _showRules.add(ShowRuleSource(rule));
      }
      _addCollections(picked.collections);
    });
  }

  /// Whole collections added in the library browser, each once.
  void _addCollections(List<CollectionSource> collections) {
    for (final collection in collections) {
      final duplicate = _collections.any(
        (c) => c.collection.serverId == collection.serverId && c.collection.itemId == collection.itemId,
      );
      if (!duplicate) _collections.add(CollectionPoolSource(collection));
    }
  }

  Future<void> _addMovies() async {
    // A filter channel's filters are its rule; whole genres are added there.
    final List<MediaItem>? picked;
    if (_kind == ChannelKind.pickedMovies) {
      final result = await _browse(movies: true);
      picked = result == null ? null : [for (final pick in result.titles) pick.item];
      if (result != null && mounted) {
        _update(() {
          _movieRules.addAll([for (final rule in result.movieRules) MovieRuleSource(rule)]);
          _addCollections(result.collections);
        });
      }
    } else {
      picked = await pickTitles(context, movies: true);
    }
    if (picked == null || !mounted) return;
    final movies = picked;
    _update(() {
      for (final movie in movies) {
        final serverId = movie.serverId;
        if (serverId == null || _movies.any((m) => m.serverId == serverId && m.movieId == movie.id)) continue;
        final year = movie.year == null ? '' : ' (${movie.year})';
        _movies.add(MovieSource(serverId: serverId, movieId: movie.id, title: '${movie.displayTitle}$year'));
      }
    });
  }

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

  Future<void> _editBlock(int? index, {bool marathon = false}) async {
    final result = await Navigator.of(context).push<BlockEditorResult>(
      MaterialPageRoute(
        builder: (_) => BlockEditorScreen(block: index == null ? null : _blocks[index], marathon: marathon),
      ),
    );
    if (result == null || !mounted) return;
    _update(() {
      final block = result.block;
      if (index == null) {
        if (block != null) _blocks.add(block);
      } else if (block == null) {
        _blocks.removeAt(index);
      } else {
        _blocks[index] = block;
      }
    });
    unawaited(_countBlockLengths());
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
    if (chosen == null) return;
    _update(() {
      _genres
        ..clear()
        ..addAll(chosen);
    });
  }

  /// The decades the year filter covers; empty for any year, and for a
  /// hand-set range that cuts through a decade.
  List<int> get _decades => _movieRule.chosenDecades;

  String get _yearsLabel {
    if (_yearFrom == null && _yearTo == null) return t.virtualChannels.any;
    final decades = _decades;
    if (decades.isNotEmpty) return _decadesLabel(decades, ', ');
    if (_yearTo == null) return t.virtualChannels.yearsFrom(year: _yearFrom!);
    if (_yearFrom == null) return t.virtualChannels.yearsTo(year: _yearTo!);
    return '$_yearFrom–$_yearTo';
  }

  /// Ticks any number of decades. None ticked means any year.
  Future<void> _chooseDecade() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.decade,
      options: [for (final d in movieDecades) (d, _decadeLabel(d))],
      selected: _decades.toSet(),
      multiple: true,
    );
    if (chosen == null) return;
    final years = MovieRule.ofDecades(chosen);
    _update(() {
      _yearFrom = years.yearFrom;
      _yearTo = years.yearTo;
      _decadeGaps = years.decades;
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
    if (chosen == null) return;
    _update(() {
      _excludedRatings
        ..clear()
        ..addAll(chosen);
    });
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

  // --- Holiday episodes and seasons ----------------------------------------

  List<Widget> _holidayRows(IconData add) {
    final vc = t.virtualChannels;
    final found = _holidayFound;
    final count = found?.values.fold<int>(
      0,
      (sum, list) =>
          sum +
          list.where((e) => !isLeftOut(e, excluded: _holiday.excluded, excludedShows: _holiday.excludedShows)).length,
    );
    return [
      _Caption(vc.holidayEpisodesCaption),
      SettingRow(
        title: vc.aroundHolidays,
        subtitle: vc.aroundHolidaysHint,
        value: _holiday.enabled ? vc.mixIn : vc.off,
        onSelect: () => _update(() => _holiday = _holiday.copyWith(enabled: !_holiday.enabled)),
      ),
      if (_holiday.enabled) ...[
        SettingRow(
          title: vc.restOfYear,
          subtitle: vc.restOfYearHint,
          value: _holiday.saveForHoliday ? vc.saved : vc.off,
          onSelect: () => _update(() => _holiday = _holiday.copyWith(saveForHoliday: !_holiday.saveForHoliday)),
        ),
        SettingRow(
          title: vc.reviewHolidayEpisodes,
          value: count == null ? vc.previewCounting : vc.holidayEpisodesFound(n: count),
          onSelect: _reviewHolidayEpisodes,
        ),
      ],
    ];
  }

  Future<void> _reviewHolidayEpisodes() async {
    final found = _holidayFound;
    if (found == null) return;
    final episodes = [for (final list in found.values) ...list];
    if (episodes.isEmpty) return;
    final result = await showMatchReview(
      context,
      title: t.virtualChannels.reviewHolidayEpisodes,
      matches: episodes,
      excluded: _holiday.excluded,
      excludedShows: _holiday.excludedShows,
      reasonFor: holidayMatchReason,
    );
    if (!mounted || result == null) return;
    _update(() => _holiday = _holiday.copyWith(excluded: result.excluded, excludedShows: result.excludedShows));
  }

  List<Widget> _seasonalRows(IconData add) {
    final vc = t.virtualChannels;
    final plan = _seasonal;
    final items = _seasonItems;
    String count(SeasonEntry e) => items == null ? '…' : '${items[e.id]?.length ?? 0}';
    final plays = plan.movies && plan.episodes ? vc.playsBoth : (plan.movies ? vc.movies : vc.episodes);
    return [
      SettingRow(title: vc.plays, value: plays, onSelect: _choosePlays),
      if (plan.episodes)
        SettingRow(
          title: vc.episodesFrom,
          value: plan.shows.isEmpty ? vc.allYourShows : vc.showsCount(n: plan.shows.length),
          onSelect: _chooseEpisodeShows,
        ),
      _YearBar(plan: plan),
      _Caption(vc.seasonsCaption),
      for (final entry in plan.entries)
        if (!entry.holiday)
          SettingRow(
            title: entry.name,
            subtitle: seasonDatesLabel(entry),
            value: count(entry),
            onSelect: () => _editSeason(entry),
          ),
      _Caption(vc.holidaysCaption),
      for (final entry in plan.entries)
        if (entry.holiday)
          SettingRow(
            title: entry.name,
            subtitle: '${seasonDatesLabel(entry)} · ${entry.mixIn ? vc.mixesIn : vc.takesOver}',
            value: count(entry),
            onSelect: () => _editSeason(entry),
          ),
      SettingRow(title: vc.addHoliday, icon: add, onSelect: _addHoliday),
      SettingRow(
        title: vc.resetSeasons,
        icon: Symbols.restart_alt_rounded,
        onSelect: () => _update(() => _seasonal = _seasonal.copyWith(entries: suggestedSeasons())),
      ),
    ];
  }

  Future<void> _choosePlays() async {
    final vc = t.virtualChannels;
    final plan = _seasonal;
    final chosen = await showChoiceDialog<int>(
      context,
      title: vc.plays,
      options: [(0, vc.playsBoth), (1, vc.movies), (2, vc.episodes)],
      selected: {plan.movies && plan.episodes ? 0 : (plan.movies ? 1 : 2)},
    );
    if (chosen == null || chosen.isEmpty) return;
    final choice = chosen.first;
    _update(() => _seasonal = _seasonal.copyWith(movies: choice != 2, episodes: choice != 1));
  }

  Future<void> _chooseEpisodeShows() async {
    final vc = t.virtualChannels;
    final chosen = await showChoiceDialog<bool>(
      context,
      title: vc.episodesFrom,
      options: [(false, vc.allYourShows), (true, vc.showsYouPick)],
      selected: {_seasonal.shows.isNotEmpty},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    if (!chosen.first) {
      _update(() => _seasonal = _seasonal.copyWith(shows: const []));
      return;
    }
    final picked = await pickTitles(context);
    if (picked == null || picked.isEmpty || !mounted) return;
    _update(() {
      _seasonal = _seasonal.copyWith(
        shows: [
          for (final show in picked)
            if (show.serverId != null) ShowSource(serverId: show.serverId!, showId: show.id, title: show.displayTitle),
        ],
      );
    });
  }

  Future<void> _editSeason(SeasonEntry entry) async {
    final result = await Navigator.of(context).push<SeasonResult>(
      MaterialPageRoute(builder: (_) => SeasonScreen(entry: entry, plan: _seasonal)),
    );
    if (result == null || !mounted) return;
    final edited = result.entry;
    _update(() {
      _seasonal = _seasonal.copyWith(
        entries: [
          for (final e in _seasonal.entries)
            if (e.id != entry.id) e else ?edited,
        ],
      );
    });
  }

  Future<void> _addHoliday() async {
    final today = DateTime.now();
    final end = today.add(const Duration(days: 7));
    final entry = SeasonEntry(
      id: const Uuid().v4(),
      name: t.virtualChannels.newHoliday,
      fromMonth: today.month,
      fromDay: today.day,
      toMonth: end.month,
      toDay: end.day,
      holiday: true,
      mixIn: true,
    );
    final result = await Navigator.of(context).push<SeasonResult>(
      MaterialPageRoute(builder: (_) => SeasonScreen(entry: entry, plan: _seasonal)),
    );
    final added = result?.entry;
    if (added == null || !mounted) return;
    _update(() => _seasonal = _seasonal.copyWith(entries: [..._seasonal.entries, added]));
  }

  // --- Save, delete, leave ---------------------------------------------------

  /// Save the channel; false (with a message) when it is not ready yet.
  Future<bool> _save() async {
    final vc = t.virtualChannels;
    if (_kind == null) {
      showErrorSnackBar(context, vc.chooseKindFirst);
      return false;
    }
    final draft = _draft();
    // A channel of only time slots or marathons is off the air between them.
    if (draft.lineup.isEmpty && draft.blocks.isEmpty && (draft.seasonal?.entries.isEmpty ?? true)) {
      showErrorSnackBar(context, _kind == ChannelKind.shows ? vc.nothingToPlayShows : vc.nothingToPlay);
      return false;
    }
    if (draft.name.isEmpty) {
      showErrorSnackBar(context, vc.nameFirst);
      return false;
    }
    final provider = context.read<VirtualChannelsProvider>();
    final navigator = Navigator.of(context);
    await provider.save(draft);
    if (!mounted) return true;
    setState(() => _leaving = true);
    navigator.pop();
    return true;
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
    if (!mounted) return;
    setState(() => _leaving = true);
    navigator.pop();
  }

  /// Back with unsaved changes: save, discard or keep editing.
  Future<void> _confirmLeave() async {
    final vc = t.virtualChannels;
    final name = _effectiveName.isEmpty ? vc.newChannel : _effectiveName;
    final chosen = await showChoiceDialog<String>(
      context,
      title: vc.unsavedTitle(name: name),
      options: [('save', vc.save), ('discard', vc.discardChanges), ('keep', vc.keepEditing)],
      selected: const {'save'},
    );
    if (!mounted) return;
    switch (chosen?.firstOrNull) {
      case 'save':
        await _save();
      case 'discard':
        setState(() => _leaving = true);
        Navigator.of(context).pop();
      default:
        break;
    }
  }

  // --- Layout ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmLeave());
      },
      child: EditorPage(
        title: _isNew ? vc.newChannel : vc.editChannel,
        body: LayoutBuilder(
          builder: (context, constraints) {
            final name = _effectiveName.isEmpty ? '…' : _effectiveName;
            final panel = _SummaryPanel(
              heading: _kind == null ? vc.thisChannel : '$_number · $name',
              summary: _summary(),
              stats: _preview,
              upcoming: _upcoming,
              saveLabel: _isNew ? vc.saveChannel : vc.saveChanges,
              onSave: _kind == null ? null : () => unawaited(_save()),
            );
            final form = _form(context);
            if (constraints.maxWidth < 900) {
              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 32),
                children: [panel, const SizedBox(height: 24), ...form],
              );
            }
            return Row(
              crossAxisAlignment: .start,
              children: [
                Expanded(
                  child: ListView(padding: const EdgeInsets.fromLTRB(32, 12, 16, 48), children: form),
                ),
                SizedBox(
                  width: 380,
                  child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(8, 12, 32, 32), child: panel),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  List<Widget> _form(BuildContext context) {
    final vc = t.virtualChannels;
    final kind = _kind;
    final add = Symbols.add_rounded;
    final overlaps = _blocks.isEmpty ? const <BlockOverlap>[] : overlapsOf(_blocks, _blockLengths);
    return [
      // 1 · Kind
      if (kind == null) ...[
        SectionLabel('1 · ${vc.kindTitle}'),
        _TileGrid(
          children: [
            for (final (index, choice) in editorKinds.indexed)
              ChoiceTile(
                icon: _kindIcon(choice),
                title: _kindTitle(choice),
                subtitle: _kindHint(choice),
                autofocus: index == 0,
                onSelect: () => _chooseKind(choice),
              ),
          ],
        ),
      ] else
        SettingRow(title: _kindTitle(kind), value: vc.change, icon: _kindIcon(kind), onSelect: _changeKind),

      if (kind != null) ...[
        // One row per part; each opens its own page, so the editor stays
        // five rows long however much the channel holds.
        SettingRow(
          title: vc.sectionWhatPlays,
          value: _whatPlaysSummary(kind),
          icon: Symbols.playlist_play_rounded,
          autofocus: !_isNew,
          onSelect: () => _openSection(vc.sectionWhatPlays, () => _whatPlays(kind, add)),
        ),
        // Every show, episode and movie the channel plays, to take any off.
        if (kind != ChannelKind.seasonal)
          SettingRow(
            title: vc.lineupTitle,
            value: _leftOut.isEmpty && _leftOutShows.isEmpty
                ? null
                : vc.lineupTakenOff(n: _leftOut.length + _leftOutShows.length),
            subtitle: vc.lineupRowHint,
            icon: Symbols.format_list_bulleted_rounded,
            onSelect: () => unawaited(_openLineup()),
          ),
        SettingRow(
          title: vc.sectionHowItPlays,
          value: _orderLabel(_pool().order),
          subtitle: _orderHint(_pool().order, kind),
          icon: Symbols.shuffle_rounded,
          onSelect: () => _openSection(vc.sectionHowItPlays, () => _howItPlays(kind)),
        ),
        SettingRow(
          title: vc.sectionSpecial,
          value: _blocks.isEmpty ? vc.none : vc.blocksCount(n: _blocks.length),
          subtitle: overlaps.isEmpty ? vc.specialHint : vc.overlapsCount(n: overlaps.length),
          icon: overlaps.isEmpty ? Symbols.event_rounded : Symbols.warning_rounded,
          onSelect: () => _openSection(vc.sectionSpecial, () => _specialRows(add)),
        ),
        if (_offersBreaks)
          SettingRow(
            title: vc.sectionBreaks,
            value: _programStartsLabel(_programStarts),
            subtitle: _programStarts == ProgramStarts.continuous
                ? null
                : [
                    switch (_breakClips) {
                      PlexBreakClips(:final collection) => collection.title,
                      ArchiveBreakClips() => vc.breakClipsArchive,
                      null => vc.breakClipsNone,
                    },
                    if (_commercialBreaks) vc.commercialBreaks,
                  ].join(' · '),
            icon: Symbols.schedule_rounded,
            onSelect: () => _openSection(vc.sectionBreaks, _breakRows),
          ),

        // Name and number
        SettingRow(
          title: vc.name,
          value: _effectiveName.isEmpty ? vc.notSet : _effectiveName,
          subtitle: _nameEdited ? null : vc.nameAutoHint,
          onSelect: _editName,
        ),
        SettingRow(title: vc.channelNumber, value: '$_number', onSelect: _editNumber),
        SettingRow(
          title: vc.bug,
          value: _bug?.label ?? vc.bugZtv,
          subtitle: vc.bugHint,
          icon: Symbols.branding_watermark_rounded,
          onSelect: () => unawaited(_chooseBug()),
        ),
        if (_otherSources.isNotEmpty) _Caption(vc.otherSources(n: _otherSources.length)),
        if (!_isNew) ...[
          const SizedBox(height: 16),
          SettingRow(title: vc.deleteChannel, icon: Symbols.delete_rounded, onSelect: _delete, destructive: true),
        ],
      ],
    ];
  }

  Future<void> _chooseBug() async {
    final choice = await pickChannelBug(context, _bug);
    if (choice == null || !mounted) return;
    setState(() => _bug = choice.bug);
  }

  /// Picked titles beyond this many show as one Manage row, so the page
  /// stays short however many there are.
  static const _inlineLimit = 5;

  /// Choose which of the picked movies stay, from a list with a filter.
  Future<void> _manageMovies() async {
    String key(MovieSource m) => '${m.serverId}|${m.movieId}';
    final kept = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.moviesCount(n: _movies.length),
      hint: t.virtualChannels.untickToRemove,
      options: [for (final m in _movies) (key(m), m.title)],
      selected: {for (final m in _movies) key(m)},
      multiple: true,
      fullScreen: true,
    );
    if (kept == null || !mounted) return;
    _update(() => _movies.removeWhere((m) => !kept.contains(key(m))));
  }

  /// Choose which of the picked collections and playlists stay.
  Future<void> _manageCollections() async {
    String key(CollectionPoolSource s) =>
        '${s.collection.serverId}|${s.collection.isPlaylist}|${s.collection.itemId}';
    final kept = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.collectionsCount(n: _collections.length),
      hint: t.virtualChannels.untickToRemove,
      options: [
        for (final s in _collections)
          (key(s), [s.collection.title, if (s.collection.isPlaylist) t.virtualChannels.playlistTag].join(' · ')),
      ],
      selected: {for (final s in _collections) key(s)},
      multiple: true,
      fullScreen: true,
    );
    if (kept == null || !mounted) return;
    _update(() => _collections.removeWhere((s) => !kept.contains(key(s))));
  }

  /// Pick one of the shows to change its seasons and episodes (or remove
  /// it), again until Back.
  Future<void> _manageShows() async {
    while (true) {
      if (!mounted || _shows.isEmpty) return;
      final chosen = await showChoiceDialog<int>(
        context,
        title: t.virtualChannels.showsCount(n: _shows.length),
        hint: t.virtualChannels.chooseShowToEdit,
        options: [
          for (final (index, show) in _shows.indexed)
            (index, '${show.title} · ${episodeFilterSummary(show.episodes)}'),
        ],
        selected: const {},
        fullScreen: true,
      );
      if (chosen == null || chosen.isEmpty || !mounted) return;
      await _editShow(chosen.first);
    }
  }

  List<Widget> _whatPlays(ChannelKind kind, IconData add) {
    final vc = t.virtualChannels;
    final collections = _collections.length > _inlineLimit
        ? [
            SettingRow(
              title: vc.collectionsCount(n: _collections.length),
              value: vc.manage,
              icon: Symbols.video_library_rounded,
              onSelect: _manageCollections,
            ),
          ]
        : [
            for (final source in _collections)
              SettingRow(
                title: source.collection.title,
                subtitle: source.collection.isPlaylist ? vc.playlistTag : vc.collection,
                value: vc.remove,
                icon: Symbols.close_rounded,
                onSelect: () => _update(() => _collections.remove(source)),
              ),
          ];
    final movies = _movies.length > _inlineLimit
        ? [
            SettingRow(
              title: vc.moviesCount(n: _movies.length),
              value: vc.manage,
              icon: Symbols.movie_rounded,
              onSelect: _manageMovies,
            ),
          ]
        : [
            for (final movie in _movies)
              SettingRow(
                title: movie.title,
                value: vc.remove,
                icon: Symbols.close_rounded,
                onSelect: () => _update(() => _movies.remove(movie)),
              ),
          ];
    final addCollection = SettingRow(
      title: _loadingCollections ? vc.loadingCollections : vc.addCollectionShort,
      icon: add,
      onSelect: _addCollection,
    );
    switch (kind) {
      case ChannelKind.oneShow:
        final show = _shows.firstOrNull;
        return [
          SettingRow(
            title: vc.show,
            value: show?.title ?? vc.chooseShow,
            icon: Symbols.tv_rounded,
            onSelect: _pickOneShow,
          ),
          if (show != null)
            SettingRow(
              title: vc.seasonsAndEpisodes,
              value: episodeFilterSummary(show.episodes),
              icon: Symbols.tune_rounded,
              onSelect: () => _editShow(0),
            ),
          ..._holidayRows(add),
        ];
      case ChannelKind.shows:
        return [
          _Caption(vc.showsYouPick),
          if (_shows.length > _inlineLimit)
            SettingRow(
              title: vc.showsCount(n: _shows.length),
              value: vc.manage,
              icon: Symbols.tv_rounded,
              onSelect: _manageShows,
            )
          else
            for (final (index, show) in _shows.indexed)
              SettingRow(
                title: show.title,
                value: episodeFilterSummary(show.episodes),
                icon: Symbols.tune_rounded,
                onSelect: () => _editShow(index),
              ),
          SettingRow(title: vc.addShows, icon: add, onSelect: _addShows),
          _Caption(vc.showsByRuleHint),
          for (final (index, rule) in _showRules.indexed)
            SettingRow(
              title: showRuleSummary(rule.rule),
              value: vc.byGenreOrTag,
              icon: Symbols.label_rounded,
              onSelect: () => _editShowRule(index),
            ),
          SettingRow(title: vc.addShowsByRule, icon: add, onSelect: () => _editShowRule(null)),
          _Caption(vc.collectionsAndPlaylists),
          ...collections,
          addCollection,
          ..._holidayRows(add),
        ];
      case ChannelKind.movieFilters:
        final servers = context.read<VirtualChannelsProvider>().servers();
        return [
          _Caption(vc.moviesThatAre),
          SettingRow(
            title: vc.genres,
            value: _genres.isEmpty ? vc.any : (_genres.toList()..sort()).join(', '),
            onSelect: _chooseGenres,
          ),
          SettingRow(title: vc.decade, value: _yearsLabel, onSelect: _chooseDecade),
          SettingRow(
            title: vc.minimumRating,
            value: _minRating == null ? vc.any : '${_ratingLabel(_minRating!)}+',
            onSelect: _chooseMinRating,
          ),
          _Caption(vc.narrowItDown),
          SettingRow(
            title: vc.longestRuntime,
            value: _maxMinutes == null ? vc.any : durationLabel(_maxMinutes!),
            onSelect: _chooseMaxMinutes,
          ),
          SettingRow(
            title: vc.onlyUnwatched,
            value: _unwatchedOnly ? vc.on : vc.off,
            onSelect: () => _update(() => _unwatchedOnly = !_unwatchedOnly),
          ),
          SettingRow(
            title: vc.leaveOutRatings,
            value: _excludedRatings.isEmpty ? vc.none : (_excludedRatings.toList()..sort()).join(', '),
            onSelect: _chooseExcludedRatings,
          ),
          if (servers.length > 1 || _serverIds.isNotEmpty)
            SettingRow(title: vc.servers, value: _serversLabel(servers), onSelect: () => _chooseServers(servers)),
          _Caption(vc.alsoPlayParticular),
          ...movies,
          ...collections,
          SettingRow(title: vc.addMovies, icon: add, onSelect: _addMovies),
          addCollection,
        ];
      case ChannelKind.seasonal:
        return _seasonalRows(add);
      case ChannelKind.pickedMovies:
        return [
          _Caption(vc.onlyListedPlays),
          for (final rule in _movieRules)
            SettingRow(
              title: movieRuleSummary(rule.rule),
              subtitle: vc.browseRuleHint,
              value: vc.remove,
              icon: Symbols.label_rounded,
              onSelect: () => _update(() => _movieRules.remove(rule)),
            ),
          ...collections,
          ...movies,
          SettingRow(title: vc.addMovies, icon: add, onSelect: _addMovies),
          addCollection,
        ];
    }
  }
}

/// One part of the channel editor on its own page: [rows] rebuilt on every
/// change to the channel, with the first row highlighted on arrival.
class _SectionPage extends StatefulWidget {
  const _SectionPage({required this.title, required this.revision, required this.rows});

  final String title;
  final ValueListenable<int> revision;
  final List<Widget> Function() rows;

  @override
  State<_SectionPage> createState() => _SectionPageState();
}

class _SectionPageState extends State<_SectionPage> {
  final _scope = FocusScopeNode(debugLabel: 'editor_section');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // A row may have asked for focus itself (the chosen order does).
      if (mounted && _scope.focusedChild == null) _scope.traversalDescendants.firstOrNull?.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => EditorPage(
    title: widget.title,
    body: FocusScope(
      node: _scope,
      child: ValueListenableBuilder<int>(
        valueListenable: widget.revision,
        builder: (context, _, _) => ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: widget.rows(),
        ),
      ),
    ),
  );
}

/// A short description of a movie rule added from the library browser,
/// e.g. "Comedy" or "1990s".
String movieRuleSummary(MovieRule rule) {
  final parts = [
    if (rule.genres.isNotEmpty) rule.genres.join(' ${t.virtualChannels.or} '),
    if (rule.chosenDecades.isNotEmpty) rule.chosenDecades.map((d) => '${d}s').join(', '),
  ];
  return parts.isEmpty ? t.virtualChannels.everyMovie : parts.join(' · ');
}

/// The year at a glance: twelve months tinted by the season covering each,
/// with today's month marked.
class _YearBar extends StatelessWidget {
  const _YearBar({required this.plan});

  final SeasonalPlan plan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final seasons = [for (final e in plan.entries) if (!e.holiday) e];
    final now = DateTime.now();
    final locale = LocaleSettings.currentLocale.intlLocaleName;
    final tints = [0.10, 0.22, 0.34, 0.46, 0.58];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          for (var month = 1; month <= 12; month++)
            Expanded(
              child: Builder(
                builder: (context) {
                  final season = seasonOn(SeasonalPlan(entries: seasons), DateTime(now.year, month, 15));
                  final index = season == null ? -1 : seasons.indexOf(season);
                  final current = month == now.month;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1),
                    child: Column(
                      children: [
                        Container(
                          height: 30,
                          alignment: Alignment.center,
                          color: index < 0
                              ? Colors.transparent
                              : theme.colorScheme.primary.withValues(alpha: tints[index % tints.length]),
                          child: Text(
                            DateFormat.MMM(locale).format(DateTime(2024, month)).characters.first.toUpperCase(),
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                        SizedBox(
                          height: 14,
                          child: current
                              ? Icon(Symbols.arrow_drop_up_rounded, size: 18, color: theme.colorScheme.primary)
                              : null,
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// Two tiles a row on wide screens, one on narrow ones.
class _TileGrid extends StatelessWidget {
  const _TileGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final perRow = constraints.maxWidth >= 640 ? 2 : 1;
        return Column(
          children: [
            for (var i = 0; i < children.length; i += perRow)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: .start,
                  children: [
                    for (var j = i; j < i + perRow; j++) ...[
                      if (j > i) const SizedBox(width: 12),
                      Expanded(child: j < children.length ? children[j] : const SizedBox()),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// A muted line explaining the rows under it.
class _Caption extends StatelessWidget {
  const _Caption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted)),
    );
  }
}

/// The panel beside the form: what the channel will do, how big it is, what
/// would be on now, and Save.
class _SummaryPanel extends StatelessWidget {
  const _SummaryPanel({
    required this.heading,
    required this.summary,
    required this.stats,
    required this.upcoming,
    required this.saveLabel,
    required this.onSave,
  });

  final String heading;
  final String summary;
  final String? stats;
  final List<(ScheduledProgram, MediaItem)> upcoming;
  final String saveLabel;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = DateTime.now();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: const BorderRadius.all(Radius.circular(16)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            Text(heading.toUpperCase(), style: theme.textTheme.labelLarge?.copyWith(color: muted, letterSpacing: 1)),
            const SizedBox(height: 12),
            Text(summary, style: theme.textTheme.titleMedium?.copyWith(height: 1.4)),
            if (stats != null) ...[
              const SizedBox(height: 12),
              Text(stats!, style: theme.textTheme.bodyLarge?.copyWith(color: muted)),
            ],
            if (upcoming.isNotEmpty) ...[
              const SizedBox(height: 16),
              Divider(color: theme.colorScheme.outlineVariant),
              const SizedBox(height: 8),
              Text(t.virtualChannels.ifTunedInNow, style: theme.textTheme.labelLarge?.copyWith(color: muted)),
              for (final (program, item) in upcoming)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(
                        program.airsAt(now)
                            ? t.virtualChannels.nowLeft(minutes: program.end.difference(now).inMinutes)
                            : formatClockTime(program.start.toLocal(), is24Hour: is24Hour),
                        style: theme.textTheme.labelMedium?.copyWith(color: muted),
                      ),
                      Text(programTitle(item), maxLines: 2, overflow: .ellipsis, style: theme.textTheme.bodyLarge),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 20),
            if (onSave != null)
              SettingRow(title: saveLabel, icon: Symbols.check_rounded, emphasized: true, onSelect: onSave!),
          ],
        ),
      ),
    );
  }
}

String _kindTitle(ChannelKind kind) => switch (kind) {
  ChannelKind.oneShow => t.virtualChannels.kindOneShow,
  ChannelKind.shows => t.virtualChannels.kindShows,
  ChannelKind.movieFilters => t.virtualChannels.kindMovieFilters,
  ChannelKind.pickedMovies => t.virtualChannels.kindPickedMovies,
  ChannelKind.seasonal => t.virtualChannels.kindSeasonal,
};

String _kindHint(ChannelKind kind) => switch (kind) {
  ChannelKind.oneShow => t.virtualChannels.kindOneShowHint,
  ChannelKind.shows => t.virtualChannels.kindShowsHint,
  ChannelKind.movieFilters => t.virtualChannels.kindMovieFiltersHint,
  ChannelKind.pickedMovies => t.virtualChannels.kindPickedMoviesHint,
  ChannelKind.seasonal => t.virtualChannels.kindSeasonalHint,
};

IconData _kindIcon(ChannelKind kind) => switch (kind) {
  ChannelKind.oneShow => Symbols.repeat_rounded,
  ChannelKind.shows => Symbols.tv_rounded,
  ChannelKind.movieFilters => Symbols.filter_list_rounded,
  ChannelKind.pickedMovies => Symbols.movie_rounded,
  ChannelKind.seasonal => Symbols.sunny_rounded,
};

String _orderHint(PoolOrder order, ChannelKind kind) => switch (order) {
  PoolOrder.shuffle => t.virtualChannels.orderShuffleHint,
  PoolOrder.inOrder => switch (kind) {
    ChannelKind.oneShow => t.virtualChannels.orderInOrderOneShowHint,
    ChannelKind.shows => t.virtualChannels.orderInOrderShowsHint,
    _ => t.virtualChannels.orderInOrderMoviesHint,
  },
  PoolOrder.alternateShows => t.virtualChannels.orderAlternateHint,
  PoolOrder.releaseDate => t.virtualChannels.orderReleaseHint,
};

String _ratingLabel(double rating) => rating == rating.roundToDouble() ? '${rating.toInt()}' : '$rating';

String _decadesLabel(List<int> decades, String separator) => decades.map(_decadeLabel).join(separator);

String _decadeLabel(int decade) => decade >= 2000 ? '${decade}s' : "'${(decade % 100).toString().padLeft(2, '0')}s";

String _orderLabel(PoolOrder order) => switch (order) {
  PoolOrder.shuffle => t.virtualChannels.orderShuffle,
  PoolOrder.inOrder => t.virtualChannels.orderInOrder,
  PoolOrder.alternateShows => t.virtualChannels.orderAlternate,
  PoolOrder.releaseDate => t.virtualChannels.releaseDate,
};
