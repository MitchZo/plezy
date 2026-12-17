/// Browse the library to fill a channel: groups on the left (all titles A to
/// Z, recently added, genres, tags, decades, collections, studios, servers),
/// the titles of the highlighted group in the middle, and for a show its
/// seasons and episodes on the right.
///
/// Built for a remote: moving onto a group shows its titles at once, Right
/// goes one column in, Left and Back go one column out, Select ticks. A whole
/// genre, tag or decade can be added as a rule in one press, so new titles
/// join the channel on their own. Back from the left column returns what was
/// ticked.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_text_field.dart';
import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../lineup_resolver.dart';
import '../program_title.dart' show seasonYear;
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// One title picked in the browser: the copy to air and, for a show, the
/// episodes chosen in the seasons column (null: the default, every regular
/// episode).
typedef BrowserPick = ({MediaItem item, EpisodeFilter? episodes});

/// What the browser returns: the titles ticked and the groups added as
/// rules.
typedef LibraryBrowserResult = ({
  List<BrowserPick> titles,
  List<ShowRule> showRules,
  List<MovieRule> movieRules,
  List<CollectionSource> collections,
});

enum BrowserGroup { all, recent, genre, tag, decade, collection, studio, server }

/// Fewer episodes than this in all, or this few per season on average, and a
/// show's episodes are listed at once under season headings instead of
/// season by season.
const _flatTotal = 15;
const _flatPerSeason = 3;

/// How many titles "Recently added" lists.
const _recentCount = 200;

const _rowHeight = 68.0;

class LibraryBrowserScreen extends StatefulWidget {
  const LibraryBrowserScreen({super.key, this.movies = false, this.single = false, this.titlesOnly = false});

  /// Browse movies instead of shows.
  final bool movies;

  /// Pick one title: Select returns it at once, and there are no rules.
  final bool single;

  /// Pick whole titles only: no rules, no seasons.
  final bool titlesOnly;

  @override
  State<LibraryBrowserScreen> createState() => _LibraryBrowserScreenState();
}

/// A title, with its copies on each server and what it is grouped by.
class _Title {
  _Title(this.copies)
    : first = copies.first,
      key = sameTitleKey(copies.first),
      sortKey = (copies.first.titleSort ?? copies.first.displayTitle).toLowerCase();

  final List<MediaItem> copies;
  final MediaItem first;
  final String key;
  final String sortKey;

  String get letter {
    final c = sortKey.isEmpty ? '#' : sortKey[0].toUpperCase();
    return c.compareTo('A') >= 0 && c.compareTo('Z') <= 0 ? c : '#';
  }

  int get addedAt => [for (final c in copies) c.addedAt ?? 0].fold(0, (a, b) => a > b ? a : b);

  Iterable<String> valuesFor(BrowserGroup group) sync* {
    switch (group) {
      case BrowserGroup.genre:
        yield* {for (final c in copies) ...?c.genres};
      case BrowserGroup.tag:
        yield* {for (final c in copies) ...?c.labels};
      case BrowserGroup.decade:
        if (first.year case final year?) yield '${year ~/ 10 * 10}';
      case BrowserGroup.collection:
        yield* {for (final c in copies) ...?c.collections};
      case BrowserGroup.studio:
        yield* {for (final c in copies) ?c.studio};
      case BrowserGroup.server:
        yield* {for (final c in copies) ?c.serverId};
      case BrowserGroup.all || BrowserGroup.recent:
        break;
    }
  }
}

/// A value of a group, e.g. the genre "Comedy", with its titles. Genres,
/// tags and collections come from the servers, and their titles load when
/// first highlighted; the other groups are worked out from the full list.
class _Value {
  _Value(this.value, this.label, {this.collection, this.titles});

  final String value;
  final String label;
  final CollectionSource? collection;
  List<_Title>? titles;
  bool failed = false;
}

/// Groups whose values and titles come straight from the servers.
const _serverGroups = {BrowserGroup.genre, BrowserGroup.tag, BrowserGroup.collection};

/// What is ticked for one title.
class _Pick {
  _Pick(this.title);

  final _Title title;

  /// The copy whose episodes were chosen; null lets the channel pick a copy.
  MediaItem? copy;
  EpisodeFilter? episodes;
}

class _LibraryBrowserScreenState extends State<LibraryBrowserScreen> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'browser_search');
  final _titlesScroll = ScrollController();
  final _titlesHeader = FocusNode(debugLabel: 'browser_titles_header');
  final Map<String, FocusNode> _leftNodes = {};
  final Map<String, FocusNode> _titleNodes = {};
  final Map<String, FocusNode> _seasonNodes = {};

  List<_Title>? _titles;
  String? _error;

  /// Each group's values, worked out once the titles load.
  final Map<BrowserGroup, List<_Value>> _values = {};

  /// The group whose values the left column lists, or null for the groups.
  BrowserGroup? _openGroup;

  /// What the middle column shows: a group (all, recent) or a group value.
  BrowserGroup _activeGroup = BrowserGroup.all;
  _Value? _activeValue;
  String _activeRow = 'g:all';
  String? _lastTitleKey;

  final Map<String, _Pick> _picked = {};
  final List<ShowRule> _showRules = [];
  final List<MovieRule> _movieRules = [];

  /// Whole collections added: titles added to them later play too.
  final List<CollectionSource> _collections = [];
  bool _finishing = false;

  /// The show whose seasons the right column lists.
  _Title? _seasonsOf;
  MediaItem? _seasonsCopy;
  Map<int, List<MediaItem>>? _seasons;
  bool _seasonsFailed = false;

  /// The season whose episodes the right column lists, or null for the
  /// seasons.
  int? _openSeason;

  bool get _movies => widget.movies;

  bool get _seasonsAllowed => !_movies && !widget.single && !widget.titlesOnly;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => setState(() {}));
    unawaited(_loadAll());
    if (!widget.single) unawaited(_loadServerGroups());
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _titlesScroll.dispose();
    _titlesHeader.dispose();
    for (final node in [..._leftNodes.values, ..._titleNodes.values, ..._seasonNodes.values]) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _node(Map<String, FocusNode> nodes, String key) => nodes.putIfAbsent(key, () => FocusNode(debugLabel: key));

  static List<_Title> _titlesOf(List<MediaItem> items) {
    final byTitle = <String, List<MediaItem>>{};
    for (final item in items) {
      byTitle.putIfAbsent(sameTitleKey(item), () => []).add(item);
    }
    return [for (final copies in byTitle.values) _Title(copies)]..sort((a, b) => a.sortKey.compareTo(b.sortKey));
  }

  /// Every title, for A to Z, recently added, search, and the groups worked
  /// out here (decades, studios, servers). Loads in the background.
  Future<void> _loadAll() async {
    final provider = context.read<VirtualChannelsProvider>();
    try {
      final items = _movies ? await provider.allMovies() : await provider.allShows();
      final titles = _titlesOf(items);
      final servers = <String, String>{
        for (final item in items)
          if (item.serverId != null) item.serverId!: item.serverName ?? item.serverId!,
      };
      for (final group in [BrowserGroup.decade, BrowserGroup.studio, BrowserGroup.server]) {
        final values = <String, _Value>{};
        for (final title in titles) {
          for (final value in title.valuesFor(group)) {
            final label = switch (group) {
              BrowserGroup.decade => '${value}s',
              BrowserGroup.server => servers[value] ?? value,
              _ => value,
            };
            (values.putIfAbsent(value.toLowerCase(), () => _Value(value, label, titles: [])).titles ??= []).add(title);
          }
        }
        final list = values.values.toList();
        if (group == BrowserGroup.decade) {
          list.sort((a, b) => b.value.compareTo(a.value));
        } else {
          list.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
        }
        _values[group] = list;
      }
      if (mounted) setState(() => _titles = titles);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list titles', error: e, stackTrace: st);
      final error = _movies ? t.virtualChannels.couldNotLoadMovies : t.virtualChannels.couldNotLoadShows;
      if (mounted) setState(() => _error = error);
    }
  }

  /// The genres, tags and collections, as the servers list them.
  Future<void> _loadServerGroups() async {
    final provider = context.read<VirtualChannelsProvider>();
    try {
      final (facets, collections) = await (
        provider.facets(movies: _movies),
        provider.collectionsOf(movies: _movies),
      ).wait;
      if (!mounted) return;
      setState(() {
        _values[BrowserGroup.genre] = [for (final genre in facets.genres) _Value(genre, genre)];
        _values[BrowserGroup.tag] = [for (final tag in facets.tags) _Value(tag, tag)];
        _values[BrowserGroup.collection] = [
          for (final collection in collections)
            _Value('${collection.serverId}/${collection.itemId}', collection.title, collection: collection),
        ];
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list genres and collections', error: e, stackTrace: st);
    }
  }

  /// Load the titles of a genre, tag or collection from the servers.
  Future<void> _loadValue(BrowserGroup group, _Value value) async {
    if (value.titles != null || value.failed) return;
    final provider = context.read<VirtualChannelsProvider>();
    try {
      final items = switch (group) {
        BrowserGroup.collection => await provider.collectionTitles(value.collection!, movies: _movies),
        BrowserGroup.tag => await provider.titlesIn(movies: _movies, tag: value.value),
        _ => await provider.titlesIn(movies: _movies, genre: value.value),
      };
      value.titles = _titlesOf(items);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list ${value.label}', error: e, stackTrace: st);
      value.failed = true;
    }
    if (mounted) setState(() {});
  }

  // ---------------------------------------------------------------- groups

  List<BrowserGroup> get _groups => [
    BrowserGroup.all,
    BrowserGroup.recent,
    for (final group in [
      BrowserGroup.genre,
      if (!_movies) BrowserGroup.tag,
      BrowserGroup.decade,
      BrowserGroup.collection,
      BrowserGroup.studio,
    ])
      if (_values[group]?.isNotEmpty ?? false) group,
    if ((_values[BrowserGroup.server]?.length ?? 0) > 1) BrowserGroup.server,
  ];

  String _groupLabel(BrowserGroup group) {
    final vc = t.virtualChannels;
    return switch (group) {
      BrowserGroup.all => vc.browseAll,
      BrowserGroup.recent => vc.browseRecent,
      BrowserGroup.genre => vc.genres,
      BrowserGroup.tag => vc.browseTags,
      BrowserGroup.decade => vc.browseDecades,
      BrowserGroup.collection => vc.browseCollections,
      BrowserGroup.studio => _movies ? vc.browseStudios : vc.browseNetworks,
      BrowserGroup.server => vc.browseServers,
    };
  }

  IconData _groupIcon(BrowserGroup group) => switch (group) {
    BrowserGroup.all => Symbols.sort_by_alpha_rounded,
    BrowserGroup.recent => Symbols.schedule_rounded,
    BrowserGroup.genre => Symbols.theater_comedy_rounded,
    BrowserGroup.tag => Symbols.label_rounded,
    BrowserGroup.decade => Symbols.calendar_month_rounded,
    BrowserGroup.collection => Symbols.video_library_rounded,
    BrowserGroup.studio => Symbols.business_rounded,
    BrowserGroup.server => Symbols.dns_rounded,
  };

  /// Whether every title of a group lists at once (no values to choose).
  bool _isFlat(BrowserGroup group) => group == BrowserGroup.all || group == BrowserGroup.recent;

  void _show(BrowserGroup group, _Value? value, String row) {
    if (value != null && _serverGroups.contains(group)) unawaited(_loadValue(group, value));
    if (_activeGroup == group && identical(_activeValue, value) && _activeRow == row) return;
    setState(() {
      _activeGroup = group;
      _activeValue = value;
      _activeRow = row;
      // The last show visited belongs to the list being left: going right
      // again starts at the top of this one.
      _lastTitleKey = null;
      _closeSeasons();
    });
    if (_titlesScroll.hasClients) _titlesScroll.jumpTo(0);
  }

  void _openValues(BrowserGroup group) {
    setState(() => _openGroup = group);
    final first = group == BrowserGroup.all ? _letters.firstOrNull : _values[group]?.firstOrNull?.value;
    if (first == null) return;
    final key = group == BrowserGroup.all ? 'l:$first' : 'v:${group.name}:$first';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(_leftNodes, key).requestFocus();
    });
  }

  void _closeValues() {
    final group = _openGroup;
    if (group == null) return;
    setState(() => _openGroup = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(_leftNodes, 'g:${group.name}').requestFocus();
    });
  }

  List<String> get _letters {
    final seen = <String>{};
    return [
      for (final title in _visibleTitles())
        if (seen.add(title.letter)) title.letter,
    ];
  }

  // ---------------------------------------------------------------- titles

  List<_Title> _visibleTitles() {
    final titles = _titles ?? const <_Title>[];
    final base = switch (_activeGroup) {
      BrowserGroup.recent => ([...titles]..sort((a, b) => b.addedAt.compareTo(a.addedAt))).take(_recentCount),
      BrowserGroup.all => titles,
      _ => _activeValue?.titles ?? const <_Title>[],
    };
    final query = _search.text.trim().toLowerCase();
    if (query.isEmpty) return base is List<_Title> ? base : base.toList();
    return [
      for (final title in base)
        if (title.first.displayTitle.toLowerCase().contains(query)) title,
    ];
  }

  /// The rule the highlighted group stands for, if it can be one.
  ({ShowRule? show, MovieRule? movie})? get _activeRule {
    final value = _activeValue;
    if (widget.single || widget.titlesOnly || value == null) return null;
    switch (_activeGroup) {
      case BrowserGroup.genre:
        return _movies
            ? (show: null, movie: MovieRule(genres: [value.value]))
            : (show: ShowRule(genres: [value.value]), movie: null);
      case BrowserGroup.tag when !_movies:
        return (show: ShowRule(tags: [value.value]), movie: null);
      case BrowserGroup.decade:
        final from = int.parse(value.value);
        return _movies
            ? (show: null, movie: MovieRule(yearFrom: from, yearTo: from + 9))
            : (show: ShowRule(yearFrom: from, yearTo: from + 9), movie: null);
      default:
        return null;
    }
  }

  int _ruleIndex(({ShowRule? show, MovieRule? movie}) rule) {
    String key(Object? r) => switch (r) {
      ShowRule(:final genres, :final tags, :final yearFrom) => 'g${genres.join()}t${tags.join()}y$yearFrom',
      MovieRule(:final genres, :final yearFrom) => 'g${genres.join()}y$yearFrom',
      _ => '',
    };
    return rule.show != null
        ? _showRules.indexWhere((r) => key(r) == key(rule.show))
        : _movieRules.indexWhere((r) => key(r) == key(rule.movie));
  }

  void _toggleRule(({ShowRule? show, MovieRule? movie}) rule) {
    final index = _ruleIndex(rule);
    setState(() {
      if (rule.show case final show?) {
        if (index >= 0) {
          _showRules.removeAt(index);
        } else {
          _showRules.add(show);
        }
      } else if (rule.movie case final movie?) {
        if (index >= 0) {
          _movieRules.removeAt(index);
        } else {
          _movieRules.add(movie);
        }
      }
    });
  }

  int _collectionIndex(CollectionSource collection) => _collections.indexWhere(
    (c) => c.serverId == collection.serverId && c.itemId == collection.itemId,
  );

  void _toggleCollection(CollectionSource collection) {
    final index = _collectionIndex(collection);
    setState(() {
      if (index >= 0) {
        _collections.removeAt(index);
      } else {
        _collections.add(collection);
      }
    });
  }

  void _toggleAll(List<_Title> titles) {
    final all = titles.every((title) => _picked.containsKey(title.key));
    setState(() {
      for (final title in titles) {
        if (all) {
          _picked.remove(title.key);
        } else {
          _picked.putIfAbsent(title.key, () => _Pick(title));
        }
      }
    });
  }

  void _toggle(_Title title) {
    if (widget.single) {
      _picked
        ..clear()
        ..[title.key] = _Pick(title);
      unawaited(_finish());
      return;
    }
    setState(() {
      if (_picked.remove(title.key) == null) _picked[title.key] = _Pick(title);
    });
  }

  /// Whether [node]'s row is on screen now. A node keeps its old context
  /// after its row is gone, and focusing it then does nothing: the focus
  /// stayed where it was and the list looked impossible to enter.
  static bool _onScreen(FocusNode? node) => node?.context?.mounted ?? false;

  void _focusTitles() {
    final key = _lastTitleKey;
    final node = key == null ? null : _titleNodes[key];
    if (_onScreen(node)) {
      node!.requestFocus();
    } else if (widget.single) {
      // Choosing one show: its list has no header to stop on, so straight
      // to the first show.
      final first = _visibleTitles().firstOrNull;
      if (first == null) return;
      if (_titlesScroll.hasClients) _titlesScroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final node = _titleNodes[first.key];
        if (mounted && _onScreen(node)) node!.requestFocus();
      });
    } else if (_onScreen(_titlesHeader)) {
      _titlesHeader.requestFocus();
    } else {
      // Scrolled away: back to the top, then onto the first row.
      if (_titlesScroll.hasClients) _titlesScroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _titlesHeader.requestFocus();
      });
    }
  }

  void _focusLeft() {
    final node = _leftNodes[_activeRow];
    if (_onScreen(node)) {
      node!.requestFocus();
    } else {
      _node(_leftNodes, 'g:${_activeGroup.name}').requestFocus();
    }
  }

  /// Scroll the titles to the first one under [letter].
  void _jumpTo(String letter) {
    final titles = _visibleTitles();
    final index = titles.indexWhere((title) => title.letter == letter);
    if (index < 0 || !_titlesScroll.hasClients) return;
    final offset = (index + 1) * _rowHeight;
    _titlesScroll.jumpTo(offset.clamp(0.0, _titlesScroll.position.maxScrollExtent).toDouble());
    _lastTitleKey = titles[index].key;
  }

  // --------------------------------------------------------------- seasons

  Future<void> _openSeasons(_Title title) async {
    if (!_seasonsAllowed) return;
    final pick = _picked[title.key];
    final copy = pick?.copy ?? title.first;
    final serverId = copy.serverId;
    if (serverId == null) return;
    setState(() {
      _seasonsOf = title;
      _seasonsCopy = copy;
      _seasons = null;
      _seasonsFailed = false;
      _openSeason = null;
    });
    try {
      final episodes = await context.read<VirtualChannelsProvider>().allEpisodes(
        ShowSource(serverId: serverId, showId: copy.id, title: copy.displayTitle),
      );
      final seasons = <int, List<MediaItem>>{};
      for (final episode in episodes) {
        seasons.putIfAbsent(episode.parentIndex ?? 1, () => []).add(episode);
      }
      if (!mounted || !identical(_seasonsOf, title)) return;
      setState(() => _seasons = {for (final n in seasons.keys.toList()..sort()) n: seasons[n]!});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _node(_seasonNodes, 'show').requestFocus();
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list episodes of ${copy.displayTitle}', error: e, stackTrace: st);
      if (mounted && identical(_seasonsOf, title)) setState(() => _seasonsFailed = true);
    }
  }

  void _closeSeasons() {
    _seasonsOf = null;
    _seasonsCopy = null;
    _seasons = null;
    _openSeason = null;
  }

  void _leaveSeasons() {
    final key = _seasonsOf?.key;
    setState(_closeSeasons);
    if (key != null) _titleNodes[key]?.requestFocus();
  }

  /// Show the seasons' episodes at once: few episodes, or few per season.
  bool get _flatSeasons {
    final seasons = _seasons;
    if (seasons == null || seasons.isEmpty) return false;
    final total = seasons.values.fold(0, (sum, list) => sum + list.length);
    return total <= _flatTotal || total / seasons.length <= _flatPerSeason;
  }

  EpisodeFilter get _filter {
    final title = _seasonsOf;
    return (title == null ? null : _picked[title.key]?.episodes) ?? const EpisodeFilter();
  }

  /// Change the open show's episodes; the show is ticked with them.
  void _setFilter(EpisodeFilter filter) {
    final title = _seasonsOf;
    if (title == null) return;
    setState(() {
      final pick = _picked.putIfAbsent(title.key, () => _Pick(title));
      pick
        ..copy = _seasonsCopy
        ..episodes = filter;
      final seasons = _seasons;
      if (seasons != null && !seasons.values.any((list) => list.any(filter.allows))) _picked.remove(title.key);
    });
  }

  /// [filter] with season bounds turned into left-out seasons, so single
  /// seasons can be turned back on.
  EpisodeFilter _unbounded(EpisodeFilter filter) {
    final seasons = _seasons?.keys ?? const <int>[];
    return EpisodeFilter(
      excludedSeasons: {
        ...filter.excludedSeasons,
        for (final n in seasons)
          if (n > 0 &&
              ((filter.seasonFrom != null && n < filter.seasonFrom!) ||
                  (filter.seasonTo != null && n > filter.seasonTo!)))
            n,
      }.toList()..sort(),
      excludedEpisodeIds: filter.excludedEpisodeIds,
      includeSpecials: filter.includeSpecials,
    );
  }

  EpisodeFilter _withSeason(EpisodeFilter filter, int season, {required bool on}) {
    final base = _unbounded(filter);
    final ids = {for (final e in _seasons?[season] ?? const <MediaItem>[]) e.id};
    return EpisodeFilter(
      excludedSeasons: [
        for (final n in base.excludedSeasons)
          if (n != season) n,
        if (!on && season > 0) season,
      ],
      excludedEpisodeIds: [
        for (final id in base.excludedEpisodeIds)
          if (!ids.contains(id)) id,
      ],
      includeSpecials: season == 0 ? on : base.includeSpecials,
    );
  }

  void _toggleSeason(int season) {
    final episodes = _seasons?[season] ?? const <MediaItem>[];
    final allOn = episodes.isNotEmpty && episodes.every(_filter.allows);
    _setFilter(_withSeason(_filter, season, on: !allOn));
  }

  void _toggleEpisode(MediaItem episode) {
    final filter = _filter;
    final season = episode.parentIndex ?? 1;
    if (filter.allows(episode)) {
      _setFilter(
        EpisodeFilter(
          seasonFrom: filter.seasonFrom,
          seasonTo: filter.seasonTo,
          excludedSeasons: filter.excludedSeasons,
          excludedEpisodeIds: [...filter.excludedEpisodeIds, episode.id],
          includeSpecials: filter.includeSpecials,
        ),
      );
      return;
    }
    final others = _seasons?[season] ?? const <MediaItem>[];
    final seasonOn = others.any(filter.allows);
    if (seasonOn) {
      _setFilter(
        EpisodeFilter(
          seasonFrom: filter.seasonFrom,
          seasonTo: filter.seasonTo,
          excludedSeasons: filter.excludedSeasons,
          excludedEpisodeIds: [
            for (final id in filter.excludedEpisodeIds)
              if (id != episode.id) id,
          ],
          includeSpecials: filter.includeSpecials,
        ),
      );
      return;
    }
    // The season was off: turn it on with only this episode.
    final on = _withSeason(filter, season, on: true);
    _setFilter(
      EpisodeFilter(
        excludedSeasons: on.excludedSeasons,
        excludedEpisodeIds: [
          ...on.excludedEpisodeIds,
          for (final e in others)
            if (e.id != episode.id) e.id,
        ],
        includeSpecials: on.includeSpecials,
      ),
    );
  }

  void _toggleWholeShow() {
    final title = _seasonsOf;
    if (title == null) return;
    setState(() {
      if (_picked.remove(title.key) == null) _picked[title.key] = _Pick(title);
    });
  }

  // ---------------------------------------------------------------- finish

  Future<void> _finish() async {
    if (_finishing) return;
    final navigator = Navigator.of(context);
    if (_picked.isEmpty && _showRules.isEmpty && _movieRules.isEmpty && _collections.isEmpty) {
      navigator.pop();
      return;
    }
    final provider = context.read<VirtualChannelsProvider>();
    setState(() => _finishing = true);
    final titles = <BrowserPick>[];
    try {
      for (final pick in _picked.values) {
        final copies = pick.title.copies;
        final MediaItem item;
        if (pick.copy case final copy?) {
          item = copy;
        } else if (copies.length == 1) {
          item = copies.single;
        } else if (_movies) {
          item = provider.preferredMovieCopy(copies);
        } else {
          // Comparing copies asks each server for the episodes: a server
          // that doesn't answer must not leave the choice hanging.
          item = await provider
              .preferredCopy(copies)
              .timeout(const Duration(seconds: 12), onTimeout: () => copies.first)
              .catchError((Object e) {
                appLogger.w('Virtual channels: could not compare copies of ${copies.first.title}', error: e);
                return copies.first;
              });
        }
        titles.add((item: item, episodes: pick.episodes));
      }
    } finally {
      if (mounted) setState(() => _finishing = false);
    }
    if (!mounted) return;
    navigator.pop<LibraryBrowserResult>((
      titles: titles,
      showRules: [..._showRules],
      movieRules: [..._movieRules],
      collections: [..._collections],
    ));
  }

  // ----------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final picked = _picked.length;
    final rules = _showRules.length + _movieRules.length + _collections.length;
    final summary = [
      if (picked > 0) vc.browsePicked(n: picked),
      if (rules > 0) vc.browseRules(n: rules),
    ].join(' · ');
    final hint = widget.single
        ? vc.browseHintSingle
        : _seasonsAllowed
        ? vc.browseHintShows
        : vc.browseHintMovies;
    return EditorPage(
      title: widget.single
          ? vc.chooseShow
          : _movies
          ? vc.addMovies
          : vc.addShows,
      onBack: _onBackFromLeft,
      body: Column(
        crossAxisAlignment: .stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
            child: Text(
              summary.isEmpty ? hint : '$summary · $hint',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted),
            ),
          ),
          if (_finishing) const LinearProgressIndicator(),
          Expanded(
            child: Row(
              crossAxisAlignment: .stretch,
              children: [
                SizedBox(width: 300, child: _leftColumn()),
                const VerticalDivider(width: 1),
                Expanded(child: _titlesColumn()),
                if (_seasonsOf != null) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(width: 420, child: _seasonsColumn()),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Back in the left column: out of a group's values, else done.
  void _onBackFromLeft() {
    if (_openGroup != null) {
      _closeValues();
    } else {
      unawaited(_finish());
    }
  }

  Widget _leftColumn() {
    final group = _openGroup;
    final rows = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: FocusableTextField(
          controller: _search,
          focusNode: _searchFocus,
          decoration: InputDecoration(labelText: t.virtualChannels.browseSearch),
          onNavigateRight: _focusTitles,
          onBack: _onBackFromLeft,
        ),
      ),
    ];
    if (group == null) {
      for (final (index, g) in _groups.indexed) {
        final row = 'g:${g.name}';
        final count = switch (g) {
          BrowserGroup.all => _titles?.length,
          BrowserGroup.recent => null,
          _ => _values[g]?.length,
        };
        rows.add(
          _Row(
            focusNode: _node(_leftNodes, row),
            autofocus: index == 0,
            icon: _groupIcon(g),
            title: _groupLabel(g),
            value: count == null ? null : '$count',
            chevron: true,
            highlighted: _activeRow == row || (_activeGroup == g && _activeValue != null),
            onFocus: _isFlat(g) ? () => _show(g, null, row) : null,
            onSelect: () => g == BrowserGroup.recent ? _focusTitles() : _openValues(g),
            onRight: _isFlat(g) ? _focusTitles : () => _openValues(g),
            onBack: _onBackFromLeft,
          ),
        );
      }
    } else if (group == BrowserGroup.all) {
      rows.add(_GroupHeading(_groupLabel(group)));
      for (final letter in _letters) {
        final row = 'l:$letter';
        rows.add(
          _Row(
            focusNode: _node(_leftNodes, row),
            title: letter,
            highlighted: _activeRow == row,
            onFocus: () {
              _show(BrowserGroup.all, null, row);
              WidgetsBinding.instance.addPostFrameCallback((_) => _jumpTo(letter));
            },
            onSelect: _focusTitles,
            onRight: _focusTitles,
            onLeft: _closeValues,
            onBack: _onBackFromLeft,
          ),
        );
      }
    } else {
      rows.add(_GroupHeading(_groupLabel(group)));
      for (final value in _values[group] ?? const <_Value>[]) {
        final row = 'v:${group.name}:${value.value}';
        rows.add(
          _Row(
            focusNode: _node(_leftNodes, row),
            title: value.label,
            value: value.titles == null ? null : '${value.titles!.length}',
            highlighted: _activeRow == row,
            onFocus: () => _show(group, value, row),
            onSelect: _focusTitles,
            onRight: _focusTitles,
            onLeft: _closeValues,
            onBack: _onBackFromLeft,
          ),
        );
      }
    }
    return ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: rows);
  }

  Widget _titlesColumn() {
    final vc = t.virtualChannels;
    final active = _activeValue;
    final whole = _activeGroup == BrowserGroup.all || _activeGroup == BrowserGroup.recent;
    if (whole ? _titles == null && _error != null : active?.failed ?? false) {
      return Center(child: Text(whole ? _error! : vc.browseCouldNotLoad));
    }
    if (whole ? _titles == null : active != null && active.titles == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final titles = _visibleTitles();
    final rule = _activeRule;
    final collection = widget.single || widget.titlesOnly ? null : active?.collection;
    final collectionAdded = collection != null && _collectionIndex(collection) >= 0;
    final Widget header;
    if (widget.single) {
      // Only a count: nothing to do there, so it never takes focus (a row
      // that did looked like the list wouldn't let you choose).
      header = Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            vc.browseCount(n: titles.length),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted),
          ),
        ),
      );
    } else if (collection != null) {
      header = _Row(
        focusNode: _titlesHeader,
        icon: collectionAdded ? Symbols.check_circle_rounded : Symbols.add_circle_rounded,
        title: collectionAdded ? vc.browseCollectionAdded : vc.browseAddCollection(n: titles.length),
        subtitle: vc.browseCollectionHint,
        emphasized: true,
        onSelect: () => _toggleCollection(collection),
        onLeft: _focusLeft,
        onBack: _focusLeft,
      );
    } else if (rule != null) {
      final added = _ruleIndex(rule) >= 0;
      header = _Row(
        focusNode: _titlesHeader,
        icon: added ? Symbols.check_circle_rounded : Symbols.add_circle_rounded,
        title: added ? vc.browseRuleAdded : vc.browseAddAsRule(n: titles.length),
        subtitle: vc.browseRuleHint,
        emphasized: true,
        onSelect: () => _toggleRule(rule),
        onLeft: _focusLeft,
        onBack: _focusLeft,
      );
    } else {
      final all = titles.isNotEmpty && titles.every((title) => _picked.containsKey(title.key));
      header = _Row(
        focusNode: _titlesHeader,
        icon: all ? Symbols.remove_done_rounded : Symbols.done_all_rounded,
        title: all ? vc.browseClearAll(n: titles.length) : vc.browseChooseAll(n: titles.length),
        onSelect: () => _toggleAll(titles),
        onLeft: _focusLeft,
        onBack: _focusLeft,
      );
    }
    if (titles.isEmpty) {
      return Column(
        crossAxisAlignment: .stretch,
        children: [
          header,
          Padding(padding: const EdgeInsets.all(24), child: Text(vc.browseNothing)),
        ],
      );
    }
    final ruleAdded = (rule != null && _ruleIndex(rule) >= 0) || collectionAdded;
    return ListView.builder(
      controller: _titlesScroll,
      itemExtent: _rowHeight,
      padding: EdgeInsets.zero,
      itemCount: titles.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return header;
        final title = titles[index - 1];
        final pick = _picked[title.key];
        final item = title.first;
        final detail = [
          if (item.year != null) '${item.year}',
          if (!_movies && item.childCount != null) vc.browseSeasons(n: item.childCount!),
          if (title.copies.length > 1) vc.serverCount(n: title.copies.length),
          if (pick?.episodes case final episodes? when !episodes.isEmpty) vc.browseSomeEpisodes,
          if (item.summary case final summary? when summary.trim().isNotEmpty) summary.trim(),
        ].join(' · ');
        return _Row(
          focusNode: _node(_titleNodes, title.key),
          check: pick != null
              ? (pick.episodes?.isEmpty ?? true ? _Check.on : _Check.some)
              : ruleAdded
              ? _Check.rule
              : _Check.off,
          title: item.displayTitle,
          subtitle: detail,
          chevron: _seasonsAllowed,
          highlighted: identical(_seasonsOf, title),
          onFocus: () {
            _lastTitleKey = title.key;
            if (_seasonsOf != null && !identical(_seasonsOf, title)) setState(_closeSeasons);
          },
          onSelect: () => _toggle(title),
          onRight: _seasonsAllowed ? () => unawaited(_openSeasons(title)) : null,
          onLeft: _focusLeft,
          onBack: _focusLeft,
        );
      },
    );
  }

  Widget _seasonsColumn() {
    final vc = t.virtualChannels;
    final title = _seasonsOf!;
    final seasons = _seasons;
    if (_seasonsFailed) return Center(child: Text(vc.couldNotLoadEpisodes));
    if (seasons == null) return const Center(child: CircularProgressIndicator());
    final filter = _filter;
    final picked = _picked.containsKey(title.key);

    _Check checkOf(List<MediaItem> episodes) {
      if (!picked) return _Check.off;
      final on = episodes.where(filter.allows).length;
      return on == 0
          ? _Check.off
          : on == episodes.length
          ? _Check.on
          : _Check.some;
    }

    String seasonName(int n) => n == 0 ? vc.specials : vc.season(n: n);

    /// "2002" beside "Season 1": the year its first episode aired.
    String? yearOf(int n, List<MediaItem> episodes) => n == 0 ? null : seasonYear(episodes)?.toString();

    Widget episodeRow(MediaItem episode) => _Row(
      focusNode: _node(_seasonNodes, 'e:${episode.id}'),
      check: picked && filter.allows(episode) ? _Check.on : _Check.off,
      title: [if (episode.index != null) 'E${episode.index}', episode.title ?? ''].join('  '),
      subtitle: episode.summary?.trim(),
      onSelect: () => _toggleEpisode(episode),
      onLeft: _openSeason != null ? () => _closeSeason() : _leaveSeasons,
      onBack: _openSeason != null ? () => _closeSeason() : _leaveSeasons,
    );

    final all = [for (final list in seasons.values) ...list];
    final rows = <Widget>[
      _GroupHeading(title.first.displayTitle),
      _Row(
        focusNode: _node(_seasonNodes, 'show'),
        check: checkOf(all),
        title: vc.browseWholeShow,
        value: vc.browseEpisodes(n: all.length),
        onSelect: _toggleWholeShow,
        onLeft: _leaveSeasons,
        onBack: _leaveSeasons,
      ),
    ];
    final open = _openSeason;
    if (open != null) {
      rows.add(_GroupHeading(seasonName(open)));
      rows.addAll([for (final episode in seasons[open] ?? const <MediaItem>[]) episodeRow(episode)]);
    } else if (_flatSeasons) {
      for (final MapEntry(key: n, value: episodes) in seasons.entries) {
        rows.add(
          _Row(
            focusNode: _node(_seasonNodes, 's:$n'),
            check: checkOf(episodes),
            title: seasonName(n),
            titleNote: yearOf(n, episodes),
            value: vc.browseEpisodes(n: episodes.length),
            emphasized: true,
            onSelect: () => _toggleSeason(n),
            onLeft: _leaveSeasons,
            onBack: _leaveSeasons,
          ),
        );
        rows.addAll([for (final episode in episodes) episodeRow(episode)]);
      }
    } else {
      final regular = [
        for (final n in seasons.keys)
          if (n > 0) n,
      ];
      if (regular.length > 2) {
        // "Only seasons 3 to 7" in two presses.
        rows.add(
          _Row(
            focusNode: _node(_seasonNodes, 'from'),
            icon: Symbols.first_page_rounded,
            title: vc.firstSeason,
            value: filter.seasonFrom == null ? vc.firstSeason : vc.season(n: filter.seasonFrom!),
            onSelect: () => unawaited(_chooseBound(from: true, seasons: regular)),
            onLeft: _leaveSeasons,
            onBack: _leaveSeasons,
          ),
        );
        rows.add(
          _Row(
            focusNode: _node(_seasonNodes, 'to'),
            icon: Symbols.last_page_rounded,
            title: vc.lastSeason,
            value: filter.seasonTo == null ? vc.latestSeason : vc.season(n: filter.seasonTo!),
            onSelect: () => unawaited(_chooseBound(from: false, seasons: regular)),
            onLeft: _leaveSeasons,
            onBack: _leaveSeasons,
          ),
        );
      }
      for (final MapEntry(key: n, value: episodes) in seasons.entries) {
        final on = picked ? episodes.where(filter.allows).length : 0;
        rows.add(
          _Row(
            focusNode: _node(_seasonNodes, 's:$n'),
            check: checkOf(episodes),
            title: seasonName(n),
            titleNote: yearOf(n, episodes),
            value: on == 0 || on == episodes.length
                ? vc.browseEpisodes(n: episodes.length)
                : vc.browseEpisodesOf(on: on, n: episodes.length),
            chevron: true,
            onSelect: () => _toggleSeason(n),
            onRight: () => _openSeasonEpisodes(n),
            onLeft: _leaveSeasons,
            onBack: _leaveSeasons,
          ),
        );
      }
    }
    return ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: rows);
  }

  /// Choose the first or last season that airs; the show is ticked.
  Future<void> _chooseBound({required bool from, required List<int> seasons}) async {
    final vc = t.virtualChannels;
    final filter = _filter;
    final lower = filter.seasonFrom;
    final chosen = await showChoiceDialog<int>(
      context,
      title: from ? vc.firstSeason : vc.lastSeason,
      options: [
        (0, from ? vc.firstSeason : vc.latestSeason),
        for (final n in seasons)
          if (from || lower == null || n >= lower) (n, vc.season(n: n)),
      ],
      selected: {(from ? filter.seasonFrom : filter.seasonTo) ?? 0},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    final n = chosen.first;
    final upper = filter.seasonTo;
    _setFilter(
      EpisodeFilter(
        seasonFrom: from ? (n == 0 ? null : n) : filter.seasonFrom,
        // A last season before the new first one no longer makes sense.
        seasonTo: from ? (upper != null && n != 0 && upper < n ? null : upper) : (n == 0 ? null : n),
        excludedSeasons: filter.excludedSeasons,
        excludedEpisodeIds: filter.excludedEpisodeIds,
        includeSpecials: filter.includeSpecials,
      ),
    );
  }

  void _openSeasonEpisodes(int season) {
    final first = _seasons?[season]?.firstOrNull;
    setState(() => _openSeason = season);
    if (first == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _node(_seasonNodes, 'e:${first.id}').requestFocus();
    });
  }

  void _closeSeason() {
    final season = _openSeason;
    setState(() => _openSeason = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && season != null) _node(_seasonNodes, 's:$season').requestFocus();
    });
  }
}

enum _Check { off, on, some, rule }

class _GroupHeading extends StatelessWidget {
  const _GroupHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      text,
      maxLines: 1,
      overflow: .ellipsis,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(color: tokens(context).textMuted),
    ),
  );
}

/// One row of a column. [onFocus] runs when the highlight lands on it.
class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    required this.onSelect,
    this.focusNode,
    this.titleNote,
    this.subtitle,
    this.value,
    this.icon,
    this.check,
    this.chevron = false,
    this.highlighted = false,
    this.emphasized = false,
    this.autofocus = false,
    this.onFocus,
    this.onLeft,
    this.onRight,
    this.onBack,
  });

  final String title;

  /// Shown after [title] in smaller type ("Season 1 – 2002").
  final String? titleNote;
  final String? subtitle;
  final String? value;
  final IconData? icon;
  final _Check? check;
  final bool chevron;
  final bool highlighted;
  final bool emphasized;
  final bool autofocus;
  final FocusNode? focusNode;
  final VoidCallback onSelect;
  final VoidCallback? onFocus;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final primary = theme.colorScheme.primary;
    final leading = switch (check) {
      _Check.on => Icon(Symbols.check_box_rounded, color: primary, fill: 1),
      _Check.some => Icon(Symbols.indeterminate_check_box_rounded, color: primary, fill: 1),
      _Check.rule => Icon(Symbols.check_rounded, color: muted),
      _Check.off => Icon(Symbols.check_box_outline_blank_rounded, color: muted),
      null => icon == null ? null : Icon(icon, color: emphasized ? primary : null),
    };
    final selected = check == _Check.on || check == _Check.some;
    return FocusableWrapper(
      // One state per node: when the list puts another item in this place,
      // the row starts fresh instead of keeping the last item's focus.
      key: focusNode == null ? null : ObjectKey(focusNode),
      focusNode: focusNode,
      autofocus: autofocus,
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      onNavigateLeft: onLeft,
      onNavigateRight: onRight,
      onBack: onBack,
      onFocusChange: (focused) {
        if (focused) onFocus?.call();
      },
      semanticLabel: selected ? t.virtualChannels.selectedSemantic(title: title) : title,
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Container(
          color: highlighted ? theme.colorScheme.primary.withValues(alpha: 0.10) : null,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              if (leading != null) ...[leading, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  mainAxisAlignment: .center,
                  crossAxisAlignment: .start,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: title,
                        children: [
                          if (titleNote case final note?)
                            TextSpan(
                              text: '  –  $note',
                              style: theme.textTheme.bodySmall?.copyWith(color: muted, fontWeight: .w400),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: .ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: emphasized || selected ? .w600 : null,
                        color: emphasized ? primary : null,
                      ),
                    ),
                    if (subtitle case final text? when text.isNotEmpty)
                      Text(
                        text,
                        maxLines: 1,
                        overflow: .ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: muted),
                      ),
                  ],
                ),
              ),
              if (value case final text?) ...[
                const SizedBox(width: 8),
                Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
              ],
              if (chevron) ...[const SizedBox(width: 4), Icon(Symbols.chevron_right_rounded, color: muted)],
            ],
          ),
        ),
      ),
    );
  }
}

/// Pick whole titles (shows, or with [movies] movies) in the library
/// browser: the copy of each to air, or null when nothing was picked.
Future<List<MediaItem>?> pickTitles(BuildContext context, {bool movies = false}) async {
  final result = await Navigator.of(context).push<LibraryBrowserResult>(
    MaterialPageRoute(builder: (_) => LibraryBrowserScreen(movies: movies, titlesOnly: true)),
  );
  return result == null ? null : [for (final pick in result.titles) pick.item];
}
