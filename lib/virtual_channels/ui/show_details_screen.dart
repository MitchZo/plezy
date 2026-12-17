import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../program_title.dart' show seasonYear;
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';
import 'match_review_screen.dart';

/// What the show settings screen decided: the show with its new episode
/// filter, or null when the show was removed from the channel.
typedef ShowDetailsResult = ({ShowSource? show});

/// A short description of [filter] for the show's row in the editor.
String episodeFilterSummary(EpisodeFilter filter) {
  final vc = t.virtualChannels;
  if (filter.isEmpty) return vc.allEpisodes;
  final from = filter.seasonFrom;
  final to = filter.seasonTo;
  final skippedSeasons = [...filter.excludedSeasons]..sort();
  final skippedEpisodes = filter.excludedEpisodeIds.length;
  return [
    if (from != null && to != null)
      from == to ? vc.season(n: from) : vc.seasonsRange(from: from, to: to)
    else if (from != null)
      vc.fromSeason(n: from)
    else if (to != null)
      vc.seasonsRange(from: 1, to: to),
    if (skippedSeasons.isNotEmpty) vc.skipsSeasons(seasons: skippedSeasons.map((s) => 'S$s').join(', ')),
    if (skippedEpisodes > 0) vc.episodesSkipped(n: skippedEpisodes),
    if (filter.includeSpecials) vc.withSpecials,
  ].join(' · ');
}

/// Which seasons and episodes of one show a channel airs: a season range,
/// seasons and single episodes to skip, and whether specials air. Done keeps
/// the changes; Back leaves them.
class ShowDetailsScreen extends StatefulWidget {
  const ShowDetailsScreen({super.key, required this.show});

  final ShowSource show;

  @override
  State<ShowDetailsScreen> createState() => _ShowDetailsScreenState();
}

class _ShowDetailsScreenState extends State<ShowDetailsScreen> {
  late EpisodeFilter _filter = widget.show.episodes;

  /// Episodes by season number (0 for specials), in episode order.
  Map<int, List<MediaItem>>? _seasons;
  String? _error;

  late final String _initialJson = jsonEncode(widget.show.episodes.toJson());

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Back keeps the changes, like Done; with none (or before the episodes
  /// load), the show stays as it was.
  void _back() {
    final changed = _seasons != null && jsonEncode(_filter.toJson()) != _initialJson;
    Navigator.of(
      context,
    ).pop<ShowDetailsResult>(changed ? (show: widget.show.withEpisodes(_filter)) : null);
  }

  Future<void> _load() async {
    try {
      final episodes = await context.read<VirtualChannelsProvider>().allEpisodes(widget.show);
      final seasons = <int, List<MediaItem>>{};
      for (final episode in episodes) {
        seasons.putIfAbsent(episode.parentIndex ?? 1, () => []).add(episode);
      }
      final sorted = {for (final n in seasons.keys.toList()..sort()) n: seasons[n]!};
      if (mounted) setState(() => _seasons = sorted);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list episodes of ${widget.show.title}', error: e, stackTrace: st);
      if (mounted) setState(() => _error = t.virtualChannels.couldNotLoadEpisodes);
    }
  }

  List<int> get _regularSeasons => [
    for (final n in _seasons?.keys ?? const <int>[])
      if (n > 0) n,
  ];

  bool get _hasSpecials => _seasons?.containsKey(0) ?? false;

  /// [_filter] with the given fields replaced; [clearFrom] and [clearTo]
  /// remove a season bound.
  EpisodeFilter _with({
    int? seasonFrom,
    bool clearFrom = false,
    int? seasonTo,
    bool clearTo = false,
    List<int>? excludedSeasons,
    List<String>? excludedEpisodeIds,
    bool? includeSpecials,
  }) => EpisodeFilter(
    seasonFrom: clearFrom ? null : seasonFrom ?? _filter.seasonFrom,
    seasonTo: clearTo ? null : seasonTo ?? _filter.seasonTo,
    excludedSeasons: excludedSeasons ?? _filter.excludedSeasons,
    excludedEpisodeIds: excludedEpisodeIds ?? _filter.excludedEpisodeIds,
    includeSpecials: includeSpecials ?? _filter.includeSpecials,
  );

  Future<void> _chooseFrom() async {
    final seasons = _regularSeasons;
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.firstSeason,
      options: [(0, t.virtualChannels.firstSeason), for (final n in seasons) (n, t.virtualChannels.season(n: n))],
      selected: {_filter.seasonFrom ?? 0},
    );
    if (chosen == null || chosen.isEmpty) return;
    final from = chosen.first;
    final to = _filter.seasonTo;
    setState(() {
      // A last season before the new first one no longer makes sense.
      _filter = from == 0 ? _with(clearFrom: true) : _with(seasonFrom: from, clearTo: to != null && to < from);
    });
  }

  Future<void> _chooseTo() async {
    final seasons = _regularSeasons;
    final from = _filter.seasonFrom;
    final chosen = await showChoiceDialog<int>(
      context,
      title: t.virtualChannels.lastSeason,
      options: [
        (0, t.virtualChannels.latestSeason),
        for (final n in seasons)
          if (from == null || n >= from) (n, t.virtualChannels.season(n: n)),
      ],
      selected: {_filter.seasonTo ?? 0},
    );
    if (chosen == null || chosen.isEmpty) return;
    final to = chosen.first;
    setState(() => _filter = to == 0 ? _with(clearTo: true) : _with(seasonTo: to));
  }

  /// Choose which episodes of [season] air. Choosing none skips the season
  /// (for specials: turns them off).
  Future<void> _chooseEpisodes(int season, List<MediaItem> episodes) async {
    final skippedSeason = season == 0 ? !_filter.includeSpecials : _filter.excludedSeasons.contains(season);
    final excluded = _filter.excludedEpisodeIds.toSet();
    final airing = {
      for (final e in episodes)
        if (!skippedSeason && !excluded.contains(e.id)) e.id,
    };
    final chosen = await showEpisodePicker(
      context,
      title: season == 0 ? t.virtualChannels.specialsThatAir : t.virtualChannels.seasonEpisodesThatAir(n: season),
      episodes: episodes,
      // A skipped season opens with every episode on, so choosing Done
      // straight away brings the whole season back.
      playing: skippedSeason ? {for (final e in episodes) e.id} : airing,
      keyOf: (e) => e.id,
      labelOf: _episodeLabel,
    );
    if (chosen == null || !mounted) return;
    final ids = {for (final e in episodes) e.id};
    final otherExcluded = [
      for (final id in _filter.excludedEpisodeIds)
        if (!ids.contains(id)) id,
    ];
    final skip = chosen.isEmpty;
    setState(() {
      _filter = _with(
        excludedEpisodeIds: [
          ...otherExcluded,
          if (!skip)
            for (final e in episodes)
              if (!chosen.contains(e.id)) e.id,
        ],
        excludedSeasons: season == 0
            ? null
            : [
                for (final s in _filter.excludedSeasons)
                  if (s != season) s,
                if (skip) season,
              ],
        includeSpecials: season == 0 ? !skip : null,
      );
    });
  }

  String _seasonValue(int season, List<MediaItem> episodes) {
    if (season == 0 && !_filter.includeSpecials) return t.virtualChannels.off;
    if (season > 0 && _filter.excludedSeasons.contains(season)) return t.virtualChannels.skipped;
    if (!_filter.inRange(season)) return t.virtualChannels.outsideRange;
    final airing = episodes.where((e) => !_filter.excludedEpisodeIds.contains(e.id)).length;
    return airing == episodes.length
        ? t.virtualChannels.allCount(n: airing)
        : t.virtualChannels.countOf(n: airing, total: episodes.length);
  }

  int _airingCount(Map<int, List<MediaItem>> seasons) =>
      seasons.values.fold<int>(0, (sum, episodes) => sum + episodes.where(_filter.allows).length);

  @override
  Widget build(BuildContext context) {
    final muted = tokens(context).textMuted;

    return EditorPage(
      title: widget.show.title,
      onBack: _back,
      body: switch ((_seasons, _error)) {
        (_, final String error) => ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(error)),
            SettingRow(
              title: t.virtualChannels.removeShow,
              icon: Symbols.delete_rounded,
              destructive: true,
              autofocus: true,
              onSelect: () => Navigator.of(context).pop<ShowDetailsResult>((show: null)),
            ),
          ],
        ),
        (null, _) => const Center(child: CircularProgressIndicator()),
        (final Map<int, List<MediaItem>> seasons, _) => ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                t.virtualChannels.episodesAir(
                  n: _airingCount(seasons),
                  total: seasons.values.fold<int>(0, (sum, e) => sum + e.length),
                ),
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: muted),
              ),
            ),
            SettingRow(
              title: t.virtualChannels.done,
              icon: Symbols.check_rounded,
              emphasized: true,
              autofocus: true,
              onSelect: () => Navigator.of(context).pop<ShowDetailsResult>((show: widget.show.withEpisodes(_filter))),
            ),
            SettingRow(
              title: t.virtualChannels.firstSeason,
              value: _filter.seasonFrom == null
                  ? t.virtualChannels.first
                  : t.virtualChannels.season(n: _filter.seasonFrom!),
              onSelect: _chooseFrom,
            ),
            SettingRow(
              title: t.virtualChannels.lastSeason,
              value: _filter.seasonTo == null
                  ? t.virtualChannels.latest
                  : t.virtualChannels.season(n: _filter.seasonTo!),
              onSelect: _chooseTo,
            ),
            if (_hasSpecials)
              SettingRow(
                title: t.virtualChannels.specials,
                value: _filter.includeSpecials ? t.virtualChannels.on : t.virtualChannels.off,
                onSelect: () => setState(() => _filter = _with(includeSpecials: !_filter.includeSpecials)),
              ),
            SectionLabel(t.virtualChannels.seasonsHint),
            for (final MapEntry(key: season, value: episodes) in seasons.entries)
              SettingRow(
                title: season == 0 ? t.virtualChannels.specials : t.virtualChannels.season(n: season),
                subtitle: season == 0 ? null : seasonYear(episodes)?.toString(),
                value: _seasonValue(season, episodes),
                onSelect: () => _chooseEpisodes(season, episodes),
              ),
            const SizedBox(height: 8),
            SettingRow(
              title: t.virtualChannels.removeShow,
              icon: Symbols.delete_rounded,
              destructive: true,
              onSelect: () => Navigator.of(context).pop<ShowDetailsResult>((show: null)),
            ),
          ],
        ),
      },
    );
  }
}

String _episodeLabel(MediaItem episode) {
  final number = episode.index;
  final title = episode.title?.trim();
  return [
    if (number != null) 'E$number',
    if (title != null && title.isNotEmpty) title,
  ].join(' · ');
}
