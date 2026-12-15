/// Reviewing what a season, holiday or holiday-episodes setting found: the
/// matches grouped by show, and leaving out whole shows or single items.
library;

import '../media/media_item.dart';
import 'seasons.dart';

/// One show's matching episodes.
class ShowMatches {
  const ShowMatches({required this.key, required this.title, required this.episodes});

  /// [showKeyOf] the episodes.
  final String key;

  /// The show's title as its first episode gives it.
  final String title;
  final List<MediaItem> episodes;
}

/// Matches grouped for review: the shows (most matches first, then by
/// title) and everything else, such as movies, one by one.
class GroupedMatches {
  const GroupedMatches({required this.shows, required this.others});

  final List<ShowMatches> shows;
  final List<MediaItem> others;
}

GroupedMatches groupMatches(List<MediaItem> matches) {
  final byShow = <String, List<MediaItem>>{};
  final others = <MediaItem>[];
  for (final item in matches) {
    final key = showKeyOf(item);
    if (key == null) {
      others.add(item);
    } else {
      (byShow[key] ??= []).add(item);
    }
  }
  final shows = [
    for (final MapEntry(:key, value: episodes) in byShow.entries)
      ShowMatches(key: key, title: episodes.first.grandparentTitle?.trim() ?? key, episodes: episodes),
  ]..sort((a, b) {
      final byCount = b.episodes.length.compareTo(a.episodes.length);
      return byCount != 0 ? byCount : a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
  return GroupedMatches(shows: shows, others: others);
}

/// How much of a show plays.
enum ShowPlay { all, some, none }

/// What is left out while reviewing: single items by key, and whole shows by
/// [showKeyOf]. Starts from the saved lists and gives back the new ones.
class MatchChoices {
  MatchChoices({required Iterable<String> excluded, required Iterable<String> excludedShows})
    : _excluded = {...excluded},
      _excludedShows = {...excludedShows};

  final Set<String> _excluded;
  final Set<String> _excludedShows;

  List<String> get excluded => _excluded.toList();
  List<String> get excludedShows => _excludedShows.toList();

  bool isShowLeftOut(ShowMatches show) => _excludedShows.contains(show.key);

  bool plays(MediaItem item) => !isLeftOut(item, excluded: _excluded, excludedShows: _excludedShows);

  ShowPlay showPlay(ShowMatches show) {
    if (isShowLeftOut(show)) return ShowPlay.none;
    final playing = show.episodes.where(plays).length;
    if (playing == show.episodes.length) return ShowPlay.all;
    return playing == 0 ? ShowPlay.none : ShowPlay.some;
  }

  int playingCount(ShowMatches show) => isShowLeftOut(show) ? 0 : show.episodes.where(plays).length;

  /// Leave out [show] whole, now and for episodes found later.
  void leaveOutShow(ShowMatches show) {
    _excludedShows.add(show.key);
    _excluded.removeAll(show.episodes.map((e) => e.globalKey));
  }

  /// Play every matching episode of [show].
  void playShow(ShowMatches show) {
    _excludedShows.remove(show.key);
    _excluded.removeAll(show.episodes.map((e) => e.globalKey));
  }

  /// Play just [playing] (episode keys) of [show]. Picking none leaves the
  /// whole show out.
  void chooseEpisodes(ShowMatches show, Set<String> playing) {
    if (playing.isEmpty) return leaveOutShow(show);
    _excludedShows.remove(show.key);
    for (final episode in show.episodes) {
      if (playing.contains(episode.globalKey)) {
        _excluded.remove(episode.globalKey);
      } else {
        _excluded.add(episode.globalKey);
      }
    }
  }

  /// Leave out every one of [shows] whole (or, with [play], play them all).
  void setAllShows(Iterable<ShowMatches> shows, {required bool play}) {
    for (final show in shows) {
      if (play) {
        playShow(show);
      } else {
        leaveOutShow(show);
      }
    }
  }

  /// Leave out every one of [items] (or, with [play], play them all).
  void setAllItems(Iterable<MediaItem> items, {required bool play}) {
    for (final item in items) {
      if (play) {
        _excluded.remove(item.globalKey);
      } else {
        _excluded.add(item.globalKey);
      }
    }
  }

  void toggle(MediaItem item) {
    if (!_excluded.remove(item.globalKey)) _excluded.add(item.globalKey);
  }
}
