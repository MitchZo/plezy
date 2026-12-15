/// Reviewing a long list of matches (a season's, a holiday's, or a show
/// channel's holiday episodes) by show: one row per show, so a show whose
/// episodes keep matching but that does not fit the theme can be left out
/// whole, with single episodes and movies still choosable.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../match_review.dart';
import '../program_title.dart';
import '../seasons.dart';
import 'editor_widgets.dart';

/// What the review left out: item keys and show keys.
typedef MatchReviewResult = ({List<String> excluded, List<String> excludedShows});

/// Why an item matched: the tag, genre or word that found it.
typedef MatchReasonFor = ({String kind, String term})? Function(MediaItem item);

/// Opens the review of [matches] (all of them, left out or not) and gives
/// back the new lists. Back keeps the changes; nothing changed gives null.
/// [reasonFor] says what found each item, shown with its description.
Future<MatchReviewResult?> showMatchReview(
  BuildContext context, {
  required String title,
  required List<MediaItem> matches,
  required List<String> excluded,
  required List<String> excludedShows,
  MatchReasonFor? reasonFor,
}) => Navigator.of(context).push<MatchReviewResult>(
  MaterialPageRoute(
    builder: (_) => MatchReviewScreen(
      title: title,
      matches: matches,
      excluded: excluded,
      excludedShows: excludedShows,
      reasonFor: reasonFor,
    ),
  ),
);

/// The line under an item in the review: what found it, then the part of
/// its description around that word (or its start).
String? matchDetail(MediaItem item, MatchReasonFor? reasonFor) {
  final vc = t.virtualChannels;
  final reason = reasonFor?.call(item);
  final found = switch (reason) {
    (kind: 'tag', :final term) => vc.foundByTag(term: term),
    (kind: 'genre', :final term) => vc.foundByGenre(term: term),
    (kind: _, :final term) => vc.foundByWord(term: term),
    null => null,
  };
  final snippet = matchSnippet(item, word: reason?.kind == 'word' ? reason?.term : null);
  final parts = [?found, ?snippet];
  return parts.isEmpty ? vc.noDescription : parts.join(' — ');
}

class MatchReviewScreen extends StatefulWidget {
  const MatchReviewScreen({
    super.key,
    required this.title,
    required this.matches,
    required this.excluded,
    required this.excludedShows,
    this.reasonFor,
  });

  final String title;
  final List<MediaItem> matches;
  final List<String> excluded;
  final List<String> excludedShows;
  final MatchReasonFor? reasonFor;

  @override
  State<MatchReviewScreen> createState() => _MatchReviewScreenState();
}

class _MatchReviewScreenState extends State<MatchReviewScreen> {
  // What found each item and its description piece don't change while the
  // screen is open: worked out once, not on every press.
  final Map<String, String?> _details = {};
  final Map<String, String?> _reasons = {};

  String? _detail(MediaItem item) => _details.putIfAbsent(item.globalKey, () => matchDetail(item, widget.reasonFor));
  late final GroupedMatches _groups = groupMatches(widget.matches);
  late final MatchChoices _choices = MatchChoices(excluded: widget.excluded, excludedShows: widget.excludedShows);
  bool _changed = false;

  void _close() => Navigator.of(context).pop<MatchReviewResult>(
    _changed ? (excluded: _choices.excluded, excludedShows: _choices.excludedShows) : null,
  );

  void _change(VoidCallback change) => setState(() {
    change();
    _changed = true;
  });

  Future<void> _chooseForShow(ShowMatches show) async {
    final vc = t.virtualChannels;
    const playAll = 0, leaveOut = 1, pick = 2;
    final choice = await showChoiceDialog<int>(
      context,
      title: show.title,
      options: [
        (playAll, vc.playEveryMatch(n: show.episodes.length)),
        (leaveOut, vc.leaveOutShow),
        (pick, vc.chooseEpisodes),
      ],
      selected: {
        switch (_choices.showPlay(show)) {
          ShowPlay.all => playAll,
          ShowPlay.none => leaveOut,
          ShowPlay.some => pick,
        },
      },
    );
    if (!mounted || choice == null || choice.isEmpty) return;
    switch (choice.first) {
      case playAll:
        _change(() => _choices.playShow(show));
      case leaveOut:
        _change(() => _choices.leaveOutShow(show));
      default:
        await _pickEpisodes(show);
    }
  }

  Future<void> _pickEpisodes(ShowMatches show) async {
    final playing = await showEpisodePicker(
      context,
      title: show.title,
      episodes: show.episodes,
      playing: {
        if (!_choices.isShowLeftOut(show))
          for (final episode in show.episodes)
            if (_choices.plays(episode)) episode.globalKey,
      },
      reasonFor: widget.reasonFor,
    );
    if (!mounted || playing == null) return;
    _change(() => _choices.chooseEpisodes(show, playing));
  }

  /// What found a show's episodes, most common first: "“christmas”, “santa claus”".
  String? _showReasons(ShowMatches show) => _reasons.putIfAbsent(show.key, () => _workOutShowReasons(show));

  String? _workOutShowReasons(ShowMatches show) {
    final reasonFor = widget.reasonFor;
    if (reasonFor == null) return null;
    final counts = <String, int>{};
    for (final episode in show.episodes) {
      final term = reasonFor(episode)?.term;
      if (term != null) counts[term] = (counts[term] ?? 0) + 1;
    }
    if (counts.isEmpty) return null;
    final terms = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    return t.virtualChannels.foundByTerms(terms: terms.take(3).map((term) => '“$term”').join(', '));
  }

  String _itemLabel(MediaItem item) => item.year == null ? programTitle(item) : '${programTitle(item)} (${item.year})';

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final muted = tokens(context).textMuted;
    final shows = _groups.shows;
    final others = _groups.others;
    final playing = widget.matches.where(_choices.plays).length;
    final showsOut = shows.where(_choices.isShowLeftOut).length;
    return EditorPage(
        title: widget.title,
        onBack: _close,
        body: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                [
                  vc.playingOfTotal(n: playing, total: widget.matches.length),
                  if (showsOut > 0) vc.showsLeftOutCount(n: showsOut),
                ].join(' · '),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(vc.reviewByShowHint, style: TextStyle(color: muted)),
            ),
            SettingRow(
              title: vc.done,
              icon: Symbols.check_rounded,
              emphasized: true,
              autofocus: true,
              onSelect: _close,
            ),
            if (shows.isNotEmpty) ...[
              SectionLabel(vc.showsHeading(n: shows.length)),
              if (shows.every((show) => _choices.showPlay(show) == ShowPlay.none))
                SettingRow(
                  title: vc.playAllShows,
                  icon: Symbols.done_all_rounded,
                  onSelect: () => _change(() => _choices.setAllShows(shows, play: true)),
                )
              else
                SettingRow(
                  title: vc.leaveOutAllShows,
                  subtitle: vc.leaveOutAllShowsHint,
                  icon: Symbols.block_rounded,
                  onSelect: () => _change(() => _choices.setAllShows(shows, play: false)),
                ),
              for (final show in shows)
                SettingRow(
                  title: show.title,
                  // One match: name the episode and show its description, so
                  // it can be judged and left out in one press.
                  subtitle: show.episodes.length == 1
                      ? [
                          programTitle(show.episodes.single),
                          ?_detail(show.episodes.single),
                        ].join(' — ')
                      : [
                          vc.episodesMatchCount(n: show.episodes.length),
                          ?_showReasons(show),
                        ].join(' · '),
                  icon: switch (_choices.showPlay(show)) {
                    ShowPlay.all => Symbols.check_circle_rounded,
                    ShowPlay.some => Symbols.contrast_rounded,
                    ShowPlay.none => Symbols.block_rounded,
                  },
                  value: switch (_choices.showPlay(show)) {
                    ShowPlay.all => vc.allPlay,
                    ShowPlay.some => vc.playingOfTotal(n: _choices.playingCount(show), total: show.episodes.length),
                    ShowPlay.none => vc.leftOutLabel,
                  },
                  onSelect: show.episodes.length == 1
                      // Leaves out (or brings back) the whole show, so later
                      // matches stay out too.
                      ? () => _change(() {
                          if (_choices.showPlay(show) == ShowPlay.none) {
                            _choices.playShow(show);
                          } else {
                            _choices.leaveOutShow(show);
                          }
                        })
                      : () => _chooseForShow(show),
                ),
            ],
            if (others.isNotEmpty) ...[
              SectionLabel(vc.moviesHeading(n: others.length)),
              if (others.every((item) => !_choices.plays(item)))
                SettingRow(
                  title: vc.playAllMovies,
                  icon: Symbols.done_all_rounded,
                  onSelect: () => _change(() => _choices.setAllItems(others, play: true)),
                )
              else
                SettingRow(
                  title: vc.leaveOutAllMovies,
                  icon: Symbols.block_rounded,
                  onSelect: () => _change(() => _choices.setAllItems(others, play: false)),
                ),
              for (final item in others)
                SettingRow(
                  title: _itemLabel(item),
                  subtitle: _detail(item),
                  icon: _choices.plays(item) ? Symbols.check_circle_rounded : Symbols.block_rounded,
                  value: _choices.plays(item) ? vc.plays : vc.leftOutLabel,
                  onSelect: () => _change(() => _choices.toggle(item)),
                ),
            ],
          ],
        ),
      );
  }
}

/// Opens a list of [episodes] to choose which play, each with a piece of
/// its description (and, with [reasonFor], what found it). [playing] and
/// the result are keys by [keyOf] (the item key unless given). Back keeps
/// the choice, like Done.
Future<Set<String>?> showEpisodePicker(
  BuildContext context, {
  required String title,
  required List<MediaItem> episodes,
  required Set<String> playing,
  MatchReasonFor? reasonFor,
  String Function(MediaItem episode)? keyOf,
  String Function(MediaItem episode)? labelOf,
}) => Navigator.of(context).push<Set<String>>(
  MaterialPageRoute(
    builder: (_) => _EpisodePickScreen(
      title: title,
      episodes: episodes,
      playing: playing,
      reasonFor: reasonFor,
      keyOf: keyOf ?? ((episode) => episode.globalKey),
      labelOf: labelOf ?? programTitle,
    ),
  ),
);

class _EpisodePickScreen extends StatefulWidget {
  const _EpisodePickScreen({
    required this.title,
    required this.episodes,
    required this.playing,
    required this.keyOf,
    required this.labelOf,
    this.reasonFor,
  });

  final String title;
  final List<MediaItem> episodes;
  final Set<String> playing;
  final String Function(MediaItem episode) keyOf;
  final String Function(MediaItem episode) labelOf;
  final MatchReasonFor? reasonFor;

  @override
  State<_EpisodePickScreen> createState() => _EpisodePickScreenState();
}

class _EpisodePickScreenState extends State<_EpisodePickScreen> {
  final Map<String, String?> _details = {};
  late final Set<String> _playing = {...widget.playing};

  void _close() => Navigator.of(context).pop<Set<String>>(_playing);

  void _setAll(bool play) => setState(() {
    _playing.clear();
    if (play) _playing.addAll(widget.episodes.map(widget.keyOf));
  });

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final episodes = widget.episodes;
    return EditorPage(
        title: widget.title,
        onBack: _close,
        body: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          itemCount: episodes.length + 5,
          itemBuilder: (context, index) {
            switch (index) {
              case 0:
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    vc.playingOfTotal(n: _playing.length, total: episodes.length),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                );
              case 1:
                return SettingRow(
                  title: vc.done,
                  icon: Symbols.check_rounded,
                  emphasized: true,
                  autofocus: true,
                  onSelect: _close,
                );
              case 2:
                return SettingRow(
                  title: vc.playAllEpisodes,
                  icon: Symbols.done_all_rounded,
                  onSelect: () => _setAll(true),
                );
              case 3:
                return SettingRow(
                  title: vc.leaveOutAllEpisodes,
                  icon: Symbols.remove_done_rounded,
                  onSelect: () => _setAll(false),
                );
              case 4:
                return SectionLabel(vc.episodes);
            }
            final episode = episodes[index - 5];
            final key = widget.keyOf(episode);
            final plays = _playing.contains(key);
            return SettingRow(
              title: widget.labelOf(episode),
              subtitle: _details.putIfAbsent(key, () => matchDetail(episode, widget.reasonFor)),
              icon: plays ? Symbols.check_circle_rounded : Symbols.block_rounded,
              value: plays ? vc.plays : vc.leftOutLabel,
              onSelect: () => setState(() {
                if (!_playing.remove(key)) _playing.add(key);
              }),
            );
          },
        ),
      );
  }
}
