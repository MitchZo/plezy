import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/snackbar_helper.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// What the show rule screen decided: the rule source, or null when it was
/// removed.
typedef ShowRuleResult = ({ShowRuleSource? source});

/// TV content ratings offered to leave out.
const showContentRatings = ['TV-Y', 'TV-Y7', 'TV-G', 'TV-PG', 'TV-14', 'TV-MA', 'NR'];

/// First years of the decades offered for show rules.
const showDecades = [1950, 1960, 1970, 1980, 1990, 2000, 2010, 2020];

/// A short description of [rule] for its row: "Animation · tag Kids".
String showRuleSummary(ShowRule rule) {
  final parts = [
    if (rule.genres.isNotEmpty) rule.genres.join(' or '),
    if (rule.tags.isNotEmpty) 'tagged ${rule.tags.join(' or ')}',
    if (rule.yearFrom != null && rule.yearTo == rule.yearFrom! + 9) '${rule.yearFrom}s',
  ];
  return parts.isEmpty ? 'Every show' : parts.join(' · ');
}

/// Edits "shows by genre or tag": every show matching a [ShowRule], with an
/// episode filter applied to each, e.g. random episodes of every show tagged
/// "Saturday cartoons". New matching shows join automatically.
class ShowRuleScreen extends StatefulWidget {
  const ShowRuleScreen({super.key, this.source});

  /// The rule to edit, or null for a new one.
  final ShowRuleSource? source;

  @override
  State<ShowRuleScreen> createState() => _ShowRuleScreenState();
}

class _ShowRuleScreenState extends State<ShowRuleScreen> {
  late final ShowRule _initial = widget.source?.rule ?? const ShowRule();
  late final Set<String> _genres = {..._initial.genres};
  late final Set<String> _tags = {..._initial.tags};
  late final Set<String> _excludedTags = {..._initial.excludedTags};
  late final Set<String> _excludedRatings = {..._initial.excludedContentRatings};
  late final Set<String> _excludedShowIds = {..._initial.excludedShowIds};
  late final Set<String> _serverIds = {..._initial.serverIds};
  late int? _yearFrom = _initial.yearFrom;
  late int? _yearTo = _initial.yearTo;
  late bool _includeSpecials = widget.source?.episodes.includeSpecials ?? false;

  ({List<String> genres, List<String> tags})? _facets;

  /// The shows the rule matches before [_excludedShowIds], once counted.
  List<MediaItem>? _matching;
  int _matchGeneration = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFacets());
    _scheduleMatch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  ShowRule _rule({bool withExclusions = true}) => ShowRule(
    genres: _genres.toList()..sort(),
    tags: _tags.toList()..sort(),
    excludedTags: _excludedTags.toList()..sort(),
    yearFrom: _yearFrom,
    yearTo: _yearTo,
    excludedContentRatings: _excludedRatings.toList()..sort(),
    excludedShowIds: withExclusions ? (_excludedShowIds.toList()..sort()) : const [],
    serverIds: _serverIds.toList()..sort(),
  );

  /// The source with this screen's rule and episode settings; other episode
  /// settings of an edited source are kept.
  ShowRuleSource _source() {
    final episodes = widget.source?.episodes ?? const EpisodeFilter();
    return ShowRuleSource(
      _rule(),
      episodes: EpisodeFilter(
        seasonFrom: episodes.seasonFrom,
        seasonTo: episodes.seasonTo,
        excludedSeasons: episodes.excludedSeasons,
        excludedEpisodeIds: episodes.excludedEpisodeIds,
        includeSpecials: _includeSpecials,
      ),
    );
  }

  Future<void> _loadFacets() async {
    try {
      final facets = await context.read<VirtualChannelsProvider>().showFacets();
      if (mounted) setState(() => _facets = facets);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list show genres and tags', error: e, stackTrace: st);
      if (mounted) setState(() => _facets = (genres: const [], tags: const []));
    }
  }

  void _update(VoidCallback change) {
    setState(change);
    _scheduleMatch();
  }

  void _scheduleMatch() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => unawaited(_match()));
  }

  Future<void> _match() async {
    final generation = ++_matchGeneration;
    setState(() => _matching = null);
    try {
      final shows = await context.read<VirtualChannelsProvider>().showsMatching(_rule(withExclusions: false));
      if (mounted && generation == _matchGeneration) setState(() => _matching = shows);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not match shows', error: e, stackTrace: st);
      if (mounted && generation == _matchGeneration) setState(() => _matching = const []);
    }
  }

  /// A multiple choice over [names] (plus any chosen names not among them),
  /// written back into [target].
  Future<void> _chooseNames(String title, List<String> names, Set<String> target) async {
    final known = {for (final n in names) n.toLowerCase()};
    final chosen = await showChoiceDialog<String>(
      context,
      title: title,
      options: [
        for (final n in names) (n, n),
        for (final n in target)
          if (!known.contains(n.toLowerCase())) (n, n),
      ],
      selected: target,
      multiple: true,
    );
    if (chosen == null) return;
    _update(() {
      target
        ..clear()
        ..addAll(chosen);
    });
  }

  Future<void> _chooseFacet({required bool tags, Set<String>? target}) async {
    final facets = _facets;
    if (facets == null) {
      showAppSnackBar(context, 'Still loading genres and tags…');
      return;
    }
    final names = tags ? facets.tags : facets.genres;
    if (names.isEmpty && (target ?? (tags ? _tags : _genres)).isEmpty) {
      showErrorSnackBar(context, tags ? 'None of your shows have tags.' : 'None of your shows have genres.');
      return;
    }
    final title = target == _excludedTags ? 'Leave out tags' : (tags ? 'Tags' : 'Genres');
    await _chooseNames(title, names, target ?? (tags ? _tags : _genres));
  }

  Future<void> _chooseDecade() async {
    final decade = _yearFrom != null && _yearTo == _yearFrom! + 9 ? _yearFrom : null;
    final custom = decade == null && (_yearFrom != null || _yearTo != null);
    final chosen = await showChoiceDialog<int>(
      context,
      title: 'First aired',
      options: [
        (0, 'Any time'),
        if (custom) (-1, _yearsLabel),
        for (final d in showDecades) (d, '${d}s'),
      ],
      selected: {decade ?? (custom ? -1 : 0)},
    );
    if (chosen == null || chosen.isEmpty || chosen.first == -1) return;
    final d = chosen.first;
    _update(() {
      _yearFrom = d == 0 ? null : d;
      _yearTo = d == 0 ? null : d + 9;
    });
  }

  Future<void> _chooseServers() async {
    final servers = context.read<VirtualChannelsProvider>().servers();
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Servers',
      options: [for (final s in servers) (s.id, s.name)],
      selected: _serverIds.isEmpty ? {for (final s in servers) s.id} : _serverIds,
      multiple: true,
    );
    if (chosen == null) return;
    _update(() {
      _serverIds.clear();
      if (chosen.length < servers.length) _serverIds.addAll(chosen);
    });
  }

  Future<void> _chooseLeftOutShows() async {
    final shows = _matching;
    if (shows == null) {
      showAppSnackBar(context, 'Still finding shows…');
      return;
    }
    if (shows.isEmpty) {
      showErrorSnackBar(context, 'No shows match yet.');
      return;
    }
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Shows that air',
      options: [for (final show in shows) (show.globalKey, show.displayTitle)],
      selected: {
        for (final show in shows)
          if (!_excludedShowIds.contains(show.globalKey)) show.globalKey,
      },
      multiple: true,
    );
    if (chosen == null) return;
    setState(() {
      final keys = {for (final show in shows) show.globalKey};
      // Keep exclusions of shows not matched right now (e.g. on an offline
      // server); replace the rest with the unticked shows.
      _excludedShowIds
        ..removeWhere(keys.contains)
        ..addAll(keys.where((key) => !chosen.contains(key)));
    });
  }

  String get _yearsLabel {
    final from = _yearFrom;
    final to = _yearTo;
    if (from == null && to == null) return 'Any time';
    if (from != null && to == from + 9 && from % 10 == 0) return '${from}s';
    return '${from ?? '…'}–${to ?? '…'}';
  }

  String _namesValue(Set<String> names, String empty) => names.isEmpty ? empty : (names.toList()..sort()).join(', ');

  @override
  Widget build(BuildContext context) {
    final muted = tokens(context).textMuted;
    final matching = _matching;
    final airing = matching?.where((s) => !_excludedShowIds.contains(s.globalKey)).length;
    final servers = context.read<VirtualChannelsProvider>().servers();

    return Scaffold(
      appBar: AppBar(title: Text(widget.source == null ? 'Shows by genre or tag' : showRuleSummary(_rule()))),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              matching == null
                  ? 'Finding shows…'
                  : '$airing show${airing == 1 ? '' : 's'} match'
                        '${_excludedShowIds.isEmpty ? '' : ' (${_excludedShowIds.length} left out)'}',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: muted),
            ),
          ),
          const SectionLabel('Shows that are'),
          SettingRow(
            title: 'Genres',
            value: _namesValue(_genres, 'Any'),
            onSelect: () => _chooseFacet(tags: false),
            autofocus: true,
          ),
          SettingRow(title: 'Tags', value: _namesValue(_tags, 'Any'), onSelect: () => _chooseFacet(tags: true)),
          SettingRow(
            title: 'First aired',
            value: _yearsLabel,
            onSelect: _chooseDecade,
          ),
          if (servers.length > 1 || _serverIds.isNotEmpty)
            SettingRow(
              title: 'Servers',
              value: _serverIds.isEmpty
                  ? 'All'
                  : [
                      for (final s in servers)
                        if (_serverIds.contains(s.id)) s.name,
                    ].join(', '),
              onSelect: _chooseServers,
            ),
          const SectionLabel('Leave out'),
          SettingRow(
            title: 'Tags',
            value: _namesValue(_excludedTags, 'None'),
            onSelect: () => _chooseFacet(tags: true, target: _excludedTags),
          ),
          SettingRow(
            title: 'Ratings',
            value: _namesValue(_excludedRatings, 'None'),
            onSelect: () => _chooseNames('Leave out ratings', showContentRatings, _excludedRatings),
          ),
          SettingRow(
            title: 'Single shows',
            value: _excludedShowIds.isEmpty ? 'None' : '${_excludedShowIds.length}',
            onSelect: _chooseLeftOutShows,
          ),
          const SectionLabel('Episodes'),
          SettingRow(
            title: 'Specials',
            value: _includeSpecials ? 'On' : 'Off',
            onSelect: () => _update(() => _includeSpecials = !_includeSpecials),
          ),
          const SizedBox(height: 8),
          SettingRow(
            title: 'Done',
            icon: Symbols.check_rounded,
            emphasized: true,
            onSelect: () => Navigator.of(context).pop<ShowRuleResult>((source: _source())),
          ),
          if (widget.source != null)
            SettingRow(
              title: 'Remove',
              icon: Symbols.delete_rounded,
              destructive: true,
              onSelect: () => Navigator.of(context).pop<ShowRuleResult>((source: null)),
            ),
        ],
      ),
    );
  }
}
