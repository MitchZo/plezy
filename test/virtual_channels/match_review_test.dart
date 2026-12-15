import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/match_review.dart';
import 'package:plezy/virtual_channels/seasons.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

MediaItem episode(String id, String show, String title, {String server = 's1'}) => testMediaItem(
  id: id,
  kind: MediaKind.episode,
  title: title,
  grandparentTitle: show,
  serverId: server,
  durationMs: 22 * 60000,
);

void main() {
  final cheers1 = episode('c1', 'Cheers', 'A Cheers Christmas');
  final cheers2 = episode('c2', 'Cheers', 'Christmas Cheers');
  final news1 = episode('n1', 'Late Night News!', 'Christmas traffic report');
  final news2 = episode('n2', 'late night news', 'Christmas weather', server: 's2');
  final news3 = episode('n3', 'Late Night News', 'Christmas shopping');
  final movie = testMediaItem(id: 'm1', title: 'Elf', year: 2003);

  test('the same show on two servers, or punctuated differently, is one show', () {
    expect(showKeyOf(news1), showKeyOf(news2));
    expect(showKeyOf(news1), showKeyOf(news3));
    expect(showKeyOf(movie), isNull);
  });

  test('matches group by show, most matches first, with movies apart', () {
    final groups = groupMatches([cheers1, news1, movie, cheers2, news2, news3]);
    expect(groups.shows.map((s) => s.title), ['Late Night News!', 'Cheers']);
    expect(groups.shows.first.episodes, hasLength(3));
    expect(groups.others, [movie]);
  });

  test('leaving out a show, picking its episodes, and playing it again', () {
    final groups = groupMatches([cheers1, cheers2, news1, news2, news3]);
    final news = groups.shows.first;
    final cheers = groups.shows.last;
    final choices = MatchChoices(excluded: [cheers1.globalKey, 'gone:item'], excludedShows: const []);

    expect(choices.showPlay(cheers), ShowPlay.some);
    expect(choices.playingCount(cheers), 1);

    choices.leaveOutShow(news);
    expect(choices.showPlay(news), ShowPlay.none);
    expect(choices.excludedShows, [news.key]);

    choices.chooseEpisodes(news, {news1.globalKey});
    expect(choices.excludedShows, isEmpty);
    expect(choices.showPlay(news), ShowPlay.some);

    choices.chooseEpisodes(news, const {});
    expect(choices.isShowLeftOut(news), isTrue);

    choices.playShow(cheers);
    expect(choices.showPlay(cheers), ShowPlay.all);
    // Exclusions of items not on the list now (an offline server) are kept.
    expect(choices.excluded, contains('gone:item'));
  });

  test('all shows or all movies can be left out, and played again, at once', () {
    final groups = groupMatches([cheers1, news1, movie]);
    final choices = MatchChoices(excluded: const [], excludedShows: const []);
    choices.setAllShows(groups.shows, play: false);
    expect(groups.shows.every((s) => choices.showPlay(s) == ShowPlay.none), isTrue);
    expect(choices.plays(movie), isTrue);
    choices.setAllItems(groups.others, play: false);
    expect(choices.plays(movie), isFalse);
    choices.setAllShows(groups.shows, play: true);
    choices.setAllItems(groups.others, play: true);
    expect(choices.excluded, isEmpty);
    expect(choices.excludedShows, isEmpty);
  });

  test('a left-out show stays out of a season, even for episodes found later', () {
    final entry = SeasonEntry(
      id: 'xmas',
      name: 'Christmas',
      fromMonth: 12,
      fromDay: 1,
      toMonth: 12,
      toDay: 25,
      words: const ['christmas'],
      excludedShows: [showKeyOf(news1)!],
    );
    final later = episode('n9', 'LATE NIGHT NEWS', 'Christmas Eve special');
    expect(seasonItems(entry, [cheers1, news1, later]), [cheers1]);

    final restored = SeasonEntry.fromJson(entry.toJson())!;
    expect(restored.excludedShows, entry.excludedShows);
  });

  test('a left-out show has no holiday episodes', () {
    final settings = HolidayEpisodes(enabled: true, excludedShows: [showKeyOf(news1)!]);
    final found = holidayEpisodesOf([cheers1, news1, news2], settings);
    final all = [for (final list in found.values) ...list];
    expect(all, [cheers1]);
    expect(HolidayEpisodes.fromJson(settings.toJson()).excludedShows, settings.excludedShows);
  });

  group('why something matched', () {
    const entry = SeasonEntry(
      id: 'xmas',
      name: 'Christmas',
      fromMonth: 12,
      fromDay: 1,
      toMonth: 12,
      toDay: 25,
      tags: ['Holiday'],
      words: ['christmas', 'santa claus'],
    );

    test('the tag, genre or word that found it', () {
      final tagged = testMediaItem(id: 't', title: 'Elf', labels: const ['holiday']);
      expect(matchReason(entry, tagged), (kind: 'tag', term: 'Holiday'));
      final worded = testMediaItem(id: 'w', title: 'Miracle', summary: 'Santa Claus goes to court.');
      expect(matchReason(entry, worded), (kind: 'word', term: 'santa claus'));
      expect(matchReason(entry, testMediaItem(id: 'n', title: 'Heat')), isNull);
      expect(holidayMatchReason(worded)?.term, 'santa claus');
    });

    test('the description piece is the part around the word', () {
      final long = testMediaItem(
        id: 'l',
        summary:
            'Sam and Diane argue about the bar budget for most of the week while Norm and Cliff '
            'plan a Christmas party that nobody else wants, until Carla takes over the whole thing '
            'and turns it into a contest with prizes for the worst sweater in Boston.',
      );
      final piece = matchSnippet(long, word: 'christmas')!;
      expect(piece, contains('Christmas party'));
      expect(piece, startsWith('…'));
      expect(piece, endsWith('…'));
      expect(piece.length, lessThan(170));

      final short = testMediaItem(id: 's', summary: 'A short one.');
      expect(matchSnippet(short, word: 'christmas'), 'A short one.');
      expect(matchSnippet(testMediaItem(id: 'e')), isNull);
    });
  });
}
