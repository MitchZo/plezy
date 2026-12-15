import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/strings.g.dart';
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
  final vc = t.virtualChannels;
  final or = ' ${vc.or} ';
  final parts = [
    if (rule.genres.isNotEmpty) rule.genres.join(or),
    if (rule.tags.isNotEmpty) vc.tagged(tags: rule.tags.join(or)),
    if (rule.yearFrom != null && rule.yearTo == rule.yearFrom! + 9) '${rule.yearFrom}s',
  ];
  return parts.isEmpty ? vc.everyShow : parts.join(' · ');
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

  /// The rule as the screen opened, to tell whether Back has anything to keep.
  late final String _initialJson;

  @override
  void initState() {
    super.initState();
    _initialJson = jsonEncode(_source().toJson());
    unawaited(_loadFacets());
    _scheduleMatch();
  }

  /// Back keeps the changes, like Done; with none, nothing is returned (a
  /// new rule left as it came is not added).
  void _back() {
    final changed = jsonEncode(_source().toJson()) != _initialJson;
    Navigator.of(context).pop<ShowRuleResult>(changed ? (source: _source()) : null);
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
      showAppSnackBar(context, t.virtualChannels.stillLoadingFacets);
      return;
    }
    final names = tags ? facets.tags : facets.genres;
    if (names.isEmpty && (target ?? (tags ? _tags : _genres)).isEmpty) {
      showErrorSnackBar(context, tags ? t.virtualChannels.noShowTags : t.virtualChannels.noShowGenres);
      return;
    }
    final vc = t.virtualChannels;
    final title = target == _excludedTags ? vc.leaveOutTags : (tags ? vc.tags : vc.genres);
    await _chooseNames(title, names, target ?? (tags ? _tags : _genres));
  }

  Future<void> _chooseDecade() async {
    final decade = _yearFrom != null && _yearTo == _yearFrom! + 9 ? _yearFrom : null;
    final custom = decade == null && (_yearFrom != null || _yearTo != null);
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.firstAired,
      options: [
        (0, t.virtualChannels.anyTime),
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
      title: t.virtualChannels.servers,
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
      showAppSnackBar(context, t.virtualChannels.stillFindingShows);
      return;
    }
    if (shows.isEmpty) {
      showErrorSnackBar(context, t.virtualChannels.noShowsMatch);
      return;
    }
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.showsThatAir,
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
    if (from == null && to == null) return t.virtualChannels.anyTime;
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

    return EditorPage(
      title: widget.source == null ? t.virtualChannels.showsByRule : showRuleSummary(_rule()),
      onBack: _back,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          SettingRow(
            title: t.virtualChannels.done,
            icon: Symbols.check_rounded,
            emphasized: true,
            autofocus: true,
            onSelect: () => Navigator.of(context).pop<ShowRuleResult>((source: _source())),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              matching == null
                  ? t.virtualChannels.findingShows
                  : [
                      t.virtualChannels.showsMatch(n: airing ?? 0),
                      if (_excludedShowIds.isNotEmpty) '(${t.virtualChannels.leftOut(n: _excludedShowIds.length)})',
                    ].join(' '),
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: muted),
            ),
          ),
          SectionLabel(t.virtualChannels.showsThatAre),
          SettingRow(
            title: t.virtualChannels.genres,
            value: _namesValue(_genres, t.virtualChannels.any),
            onSelect: () => _chooseFacet(tags: false),
          ),
          SettingRow(
            title: t.virtualChannels.tags,
            value: _namesValue(_tags, t.virtualChannels.any),
            onSelect: () => _chooseFacet(tags: true),
          ),
          SettingRow(
            title: t.virtualChannels.firstAired,
            value: _yearsLabel,
            onSelect: _chooseDecade,
          ),
          if (servers.length > 1 || _serverIds.isNotEmpty)
            SettingRow(
              title: t.virtualChannels.servers,
              value: _serverIds.isEmpty
                  ? t.virtualChannels.all
                  : [
                      for (final s in servers)
                        if (_serverIds.contains(s.id)) s.name,
                    ].join(', '),
              onSelect: _chooseServers,
            ),
          SectionLabel(t.virtualChannels.leaveOut),
          SettingRow(
            title: t.virtualChannels.tags,
            value: _namesValue(_excludedTags, t.virtualChannels.none),
            onSelect: () => _chooseFacet(tags: true, target: _excludedTags),
          ),
          SettingRow(
            title: t.virtualChannels.ratings,
            value: _namesValue(_excludedRatings, t.virtualChannels.none),
            onSelect: () => _chooseNames(t.virtualChannels.leaveOutRatings, showContentRatings, _excludedRatings),
          ),
          SettingRow(
            title: t.virtualChannels.singleShows,
            value: _excludedShowIds.isEmpty ? t.virtualChannels.none : '${_excludedShowIds.length}',
            onSelect: _chooseLeftOutShows,
          ),
          SectionLabel(t.virtualChannels.episodes),
          SettingRow(
            title: t.virtualChannels.specials,
            value: _includeSpecials ? t.virtualChannels.on : t.virtualChannels.off,
            onSelect: () => _update(() => _includeSpecials = !_includeSpecials),
          ),
          const SizedBox(height: 8),
          if (widget.source != null)
            SettingRow(
              title: t.virtualChannels.remove,
              icon: Symbols.delete_rounded,
              destructive: true,
              onSelect: () => Navigator.of(context).pop<ShowRuleResult>((source: null)),
            ),
        ],
      ),
    );
  }
}
