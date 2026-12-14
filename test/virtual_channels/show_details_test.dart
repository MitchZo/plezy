import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/ui/show_details_screen.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

void main() {
  group('episodeFilterSummary', () {
    test('describes an empty filter as every episode', () {
      expect(episodeFilterSummary(const EpisodeFilter()), 'All episodes');
    });

    test('describes the season range', () {
      expect(episodeFilterSummary(const EpisodeFilter(seasonFrom: 1, seasonTo: 5)), 'Seasons 1–5');
      expect(episodeFilterSummary(const EpisodeFilter(seasonFrom: 3, seasonTo: 3)), 'Season 3');
      expect(episodeFilterSummary(const EpisodeFilter(seasonFrom: 4)), 'From season 4');
      expect(episodeFilterSummary(const EpisodeFilter(seasonTo: 2)), 'Seasons 1–2');
    });

    test('lists skipped seasons, skipped episodes and specials', () {
      expect(
        episodeFilterSummary(
          const EpisodeFilter(excludedSeasons: [7, 3], excludedEpisodeIds: ['a', 'b'], includeSpecials: true),
        ),
        'skips S3, S7 · 2 episodes skipped · with specials',
      );
      expect(episodeFilterSummary(const EpisodeFilter(excludedEpisodeIds: ['a'])), '1 episode skipped');
    });
  });

  test('inRange keeps specials and applies the bounds to other seasons', () {
    const filter = EpisodeFilter(seasonFrom: 2, seasonTo: 4);
    expect(filter.inRange(0), isTrue);
    expect(filter.inRange(1), isFalse);
    expect(filter.inRange(2), isTrue);
    expect(filter.inRange(4), isTrue);
    expect(filter.inRange(5), isFalse);
  });

  test('withEpisodes keeps the show and replaces its filter', () {
    const show = ShowSource(serverId: 'srv', showId: '10', title: 'Cheers');
    final edited = show.withEpisodes(const EpisodeFilter(seasonTo: 3));
    expect(edited.serverId, 'srv');
    expect(edited.showId, '10');
    expect(edited.title, 'Cheers');
    expect(edited.episodes.seasonTo, 3);
  });
}
