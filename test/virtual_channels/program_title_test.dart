import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/program_title.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

void main() {
  test('an episode shows the show, the episode code and the episode title', () {
    final item = testMediaItem(
      id: 'e1',
      kind: MediaKind.episode,
      title: 'Pilot',
      grandparentTitle: 'Cheers',
      parentIndex: 1,
      index: 1,
    );
    expect(programTitle(item), 'Cheers · S1E1 · Pilot');
  });

  test('an episode without numbers or a title still names its show', () {
    final item = testMediaItem(id: 'e2', kind: MediaKind.episode, grandparentTitle: 'Cheers');
    expect(programTitle(item), 'Cheers');
  });

  test('a movie keeps its own title', () {
    final item = testMediaItem(id: 'm1', kind: MediaKind.movie, title: 'Alien');
    expect(programTitle(item), 'Alien');
  });

  group('guideTitle', () {
    MediaItem episode({String? title, int? season, int? index}) => testMediaItem(
      id: 'e',
      kind: MediaKind.episode,
      title: title,
      grandparentTitle: 'Cheers',
      parentIndex: season,
      index: index,
    );

    test("a one-show channel names the episode, not the show", () {
      expect(
        guideTitle(episode(title: "Coach's Daughter", season: 2, index: 5), ChannelKind.oneShow),
        "Coach's Daughter",
      );
    });

    test('an untitled episode on a one-show channel falls back to its code', () {
      expect(guideTitle(episode(season: 2, index: 5), ChannelKind.oneShow), 'S2E5');
      expect(guideTitle(episode(title: 'Cheers', index: 5), ChannelKind.oneShow), 'E5');
    });

    test('an episode with no title or numbers on a one-show channel still names its show', () {
      expect(guideTitle(episode(), ChannelKind.oneShow), 'Cheers');
    });

    test('mixed channels keep the show for context', () {
      final item = episode(title: "Coach's Daughter", season: 2, index: 5);
      for (final kind in ChannelKind.values.where((k) => k != ChannelKind.oneShow)) {
        expect(guideTitle(item, kind), "Cheers · S2E5 · Coach's Daughter", reason: kind.id);
      }
    });

    test('a movie keeps its title on any channel', () {
      final movie = testMediaItem(id: 'm', kind: MediaKind.movie, title: 'Alien');
      expect(guideTitle(movie, ChannelKind.oneShow), 'Alien');
    });
  });

  test("a season's year is when its first episode aired", () {
    MediaItem episode(int index, {String? aired, int? year}) => testMediaItem(
      id: 'e$index',
      kind: MediaKind.episode,
      index: index,
      originallyAvailableAt: aired,
      year: year,
    );
    expect(seasonYear([episode(2, aired: '2003-01-08'), episode(1, aired: '2002-09-24')]), 2002);
    expect(seasonYear([episode(1, year: 1999)]), 1999);
    expect(seasonYear([episode(1)]), isNull);
    expect(seasonYear(const []), isNull);
  });
}
