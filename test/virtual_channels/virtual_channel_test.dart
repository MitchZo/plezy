import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

void main() {
  group('MovieRule', () {
    test('checks the year range', () {
      const rule = MovieRule(yearFrom: 1980, yearTo: 1989);
      expect(rule.matches(testMediaItem(year: 1985)), isTrue);
      expect(rule.matches(testMediaItem(year: 1979)), isFalse);
      expect(rule.matches(testMediaItem(year: 1990)), isFalse);
      expect(rule.matches(testMediaItem()), isFalse);
    });

    test('several decades with one skipped leave the skipped decade out', () {
      final rule = MovieRule.ofDecades({1990, 1960});
      expect(rule.matches(testMediaItem(year: 1965)), isTrue);
      expect(rule.matches(testMediaItem(year: 1999)), isTrue);
      expect(rule.matches(testMediaItem(year: 1985)), isFalse);
      expect(rule.matches(testMediaItem(year: 2000)), isFalse);
      expect(rule.matches(testMediaItem()), isFalse);
      expect(rule.chosenDecades, [1960, 1990]);
    });

    test('neighbouring decades are stored as a plain year range', () {
      final rule = MovieRule.ofDecades({1980, 1990});
      expect(rule.toJson(), {'yearFrom': 1980, 'yearTo': 1999});
      expect(rule.chosenDecades, [1980, 1990]);
      expect(rule.matches(testMediaItem(year: 1989)), isTrue);
    });

    test('no decades means any year', () {
      final rule = MovieRule.ofDecades({});
      expect(rule.toJson(), isEmpty);
      expect(rule.matches(testMediaItem()), isTrue);
    });

    test('skipped decades survive a JSON round trip', () {
      final rule = MovieRule.fromJson(MovieRule.ofDecades({1960, 1990}).toJson());
      expect(rule.chosenDecades, [1960, 1990]);
      expect(rule.matches(testMediaItem(year: 1975)), isFalse);
    });

    test('a year range that cuts through a decade names no decades', () {
      expect(const MovieRule(yearFrom: 1985, yearTo: 1994).chosenDecades, isEmpty);
      expect(const MovieRule(yearFrom: 1980).chosenDecades, isEmpty);
    });

    test('checks rating, length, watched state and content rating', () {
      const rule = MovieRule(
        minRating: 7,
        maxDurationMinutes: 95,
        unwatchedOnly: true,
        excludedContentRatings: ['NC-17'],
      );
      final good = testMediaItem(rating: 7.5, durationMs: 90 * 60000, viewCount: 0, contentRating: 'R');
      expect(rule.matches(good), isTrue);
      expect(rule.matches(testMediaItem(rating: 6.9, durationMs: 90 * 60000)), isFalse);
      expect(rule.matches(testMediaItem(rating: 8, durationMs: 120 * 60000)), isFalse);
      expect(rule.matches(testMediaItem(rating: 8, durationMs: 90 * 60000, viewCount: 2)), isFalse);
      expect(rule.matches(testMediaItem(rating: 8, durationMs: 90 * 60000, contentRating: 'nc-17')), isFalse);
    });

    test('matches genres case-insensitively, and only when the item lists them', () {
      const rule = MovieRule(genres: ['Action', 'Thriller']);
      expect(rule.matches(testMediaItem(genres: ['action'])), isTrue);
      expect(rule.matches(testMediaItem(genres: ['Comedy'])), isFalse);
      expect(rule.matches(testMediaItem()), isTrue);
    });
  });

  group('ShowRule', () {
    test('matches genre and tag, and honours exclusions', () {
      MediaItem show({String id = '1', List<String>? genres, List<String>? labels}) =>
          testMediaItem(id: id, kind: MediaKind.show, serverId: 'srv', genres: genres, labels: labels);
      final rule = ShowRule(
        genres: const ['Animation'],
        tags: const ['Saturday cartoons'],
        excludedShowIds: [show(id: '99').globalKey],
      );
      expect(rule.matches(show(genres: ['Animation'], labels: ['saturday cartoons'])), isTrue);
      expect(rule.matches(show(genres: ['Drama'], labels: ['Saturday cartoons'])), isFalse);
      expect(rule.matches(show(genres: ['Animation'], labels: ['Sunday'])), isFalse);
      expect(rule.matches(show(id: '99', genres: ['Animation'], labels: ['Saturday cartoons'])), isFalse);
    });

    test('leaves out shows with an excluded tag', () {
      const rule = ShowRule(excludedTags: ['Scary']);
      expect(rule.matches(testMediaItem(kind: MediaKind.show, labels: ['scary'])), isFalse);
      expect(rule.matches(testMediaItem(kind: MediaKind.show, labels: ['Fun'])), isTrue);
    });
  });

  group('episodes', () {
    final episodes = [
      for (final (season, episode) in [(2, 1), (1, 2), (0, 1), (1, 1), (3, 1), (2, 2)])
        testMediaItem(
          id: 's${season}e$episode',
          kind: MediaKind.episode,
          parentIndex: season,
          index: episode,
          durationMs: 22 * 60000,
        ),
    ];

    test('come in season and episode order, without specials by default', () {
      expect(episodesInOrder(episodes, const EpisodeFilter()).map((e) => e.id), [
        's1e1',
        's1e2',
        's2e1',
        's2e2',
        's3e1',
      ]);
    });

    test('can be limited to a season range', () {
      const filter = EpisodeFilter(seasonFrom: 1, seasonTo: 2);
      expect(episodesInOrder(episodes, filter).map((e) => e.id), ['s1e1', 's1e2', 's2e1', 's2e2']);
    });

    test('can leave out seasons and single episodes, or include specials', () {
      const filter = EpisodeFilter(excludedSeasons: [2], excludedEpisodeIds: ['s1e2'], includeSpecials: true);
      expect(episodesInOrder(episodes, filter).map((e) => e.id), ['s0e1', 's1e1', 's3e1']);
    });
  });

  test('interleave lets shows take turns', () {
    expect(
      interleave([
        ['a1', 'a2', 'a3'],
        ['b1'],
        ['c1', 'c2'],
      ]),
      ['a1', 'b1', 'c1', 'a2', 'c2', 'a3'],
    );
  });

  group('marathon helpers', () {
    test('sortByRelease orders by date, then year, keeping undated items last', () {
      final items = [
        testMediaItem(id: 'c', originallyAvailableAt: '2003-12-17'),
        testMediaItem(id: 'none'),
        testMediaItem(id: 'a', originallyAvailableAt: '2001-12-19'),
        testMediaItem(id: 'b', year: 2002),
      ];
      expect(sortByRelease(items).map((i) => i.id), ['a', 'b', 'c', 'none']);
    });

    test('sliceRange is 1-based and inclusive', () {
      final items = [1, 2, 3, 4, 5, 6];
      expect(sliceRange(items, 1, 3), [1, 2, 3]);
      expect(sliceRange(items, 4, null), [4, 5, 6]);
      expect(sliceRange(items, 5, 99), [5, 6]);
      expect(sliceRange(items, 7, null), isEmpty);
    });

    test('only videos with a length can air', () {
      expect(isSchedulable(testMediaItem(durationMs: 60000)), isTrue);
      expect(isSchedulable(testMediaItem()), isFalse);
    });
  });

  group('JSON', () {
    test('a channel with every kind of source and block survives a round trip', () {
      final channel = VirtualChannel(
        id: 'c1',
        number: 104,
        name: 'Cartoon Network',
        lineup: const ContentPool(
          order: PoolOrder.alternateShows,
          sources: [
            ShowSource(
              serverId: 'srv',
              showId: '10',
              title: 'Show A',
              episodes: EpisodeFilter(seasonFrom: 1, seasonTo: 4, excludedSeasons: [3], excludedEpisodeIds: ['77']),
            ),
            ShowRuleSource(
              ShowRule(genres: ['Animation'], tags: ['Kids'], excludedShowIds: ['srv:5']),
              episodes: EpisodeFilter(includeSpecials: true),
            ),
            MovieRuleSource(MovieRule(genres: ['Family'], maxDurationMinutes: 100)),
            MovieSource(serverId: 'srv', movieId: '42', title: 'Alien (1979)'),
            CollectionPoolSource(CollectionSource(serverId: 'srv', itemId: '3', title: 'Shorts', isPlaylist: true)),
          ],
        ),
        countsTowardHistory: true,
        blocks: [
          const TimeSlotBlock(
            id: 'sat',
            title: 'Saturday morning cartoons',
            recurrence: Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 360),
            pool: ContentPool(sources: [ShowRuleSource(ShowRule(tags: ['Saturday cartoons']))]),
            lengthMinutes: 240,
          ),
          MarathonBlock(
            id: 'bttf',
            title: 'Back to the Future',
            recurrence: Recurrence.once(date: DateTime(2027, 1, 3), startMinute: 840),
            source: const CollectionSource(serverId: 'srv', itemId: '7', title: 'BTTF'),
            order: MarathonOrder.collection,
            fromIndex: 2,
            toIndex: 3,
          ),
        ],
      );

      final copy = VirtualChannel.fromJson(channel.toJson());
      expect(copy.toJson(), channel.toJson());
      expect(copy.lineup.sources, hasLength(5));
      expect(copy.lineup.sources[3], isA<MovieSource>());
      expect(copy.blocks.first, isA<TimeSlotBlock>());
      expect((copy.blocks.last as MarathonBlock).recurrence.date, DateTime(2027, 1, 3));
    });

    test('unknown sources and blocks are dropped; missing values fall back to defaults', () {
      final channel = VirtualChannel.fromJson(const {
        'id': 'x',
        'lineup': {
          'order': 'nope',
          'sources': [
            {'type': 'future-thing'},
          ],
        },
        'blocks': [
          {'type': 'nope'},
        ],
      });
      expect(channel.lineup.order, PoolOrder.shuffle);
      expect(channel.lineup.sources, isEmpty);
      expect(channel.blocks, isEmpty);
    });
  });

  group('channel kind', () {
    VirtualChannel channelWith(List<PoolSource> sources, {ChannelKind? kind}) =>
        VirtualChannel(id: 'c', number: 101, name: 'C', lineup: ContentPool(sources: sources), kind: kind);

    test('is saved and loaded', () {
      final channel = channelWith(const [], kind: ChannelKind.pickedMovies);
      expect(VirtualChannel.fromJson(channel.toJson()).kind, ChannelKind.pickedMovies);
    });

    test('an older channel gets the kind its lineup fits', () {
      const show = ShowSource(serverId: 's', showId: '1', title: 'Cheers');
      expect(channelWith(const [show]).effectiveKind, ChannelKind.oneShow);
      expect(
        channelWith(const [show, ShowSource(serverId: 's', showId: '2', title: 'Frasier')]).effectiveKind,
        ChannelKind.shows,
      );
      expect(
        channelWith(const [MovieRuleSource(MovieRule(genres: ['Action']))]).effectiveKind,
        ChannelKind.movieFilters,
      );
      expect(
        channelWith(const [MovieSource(serverId: 's', movieId: '9', title: 'Alien')]).effectiveKind,
        ChannelKind.pickedMovies,
      );
      expect(
        channelWith(const [CollectionPoolSource(CollectionSource(serverId: 's', itemId: 'x', title: 'Oscars'))])
            .effectiveKind,
        ChannelKind.pickedMovies,
      );
    });

    test('a saved kind wins over the lineup', () {
      const show = ShowSource(serverId: 's', showId: '1', title: 'Cheers');
      expect(channelWith(const [show], kind: ChannelKind.shows).effectiveKind, ChannelKind.shows);
    });
  });

  test('release-date order is saved and loaded', () {
    const pool = ContentPool(order: PoolOrder.releaseDate);
    expect(ContentPool.fromJson(pool.toJson()).order, PoolOrder.releaseDate);
  });
}
