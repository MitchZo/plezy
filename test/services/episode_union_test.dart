import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/services/episode_union.dart';

import '../test_helpers/media_items.dart';

MediaItem season(String serverId, int number) => testMediaItem(
  id: 'season-$number-on-$serverId',
  kind: MediaKind.season,
  serverId: serverId,
  title: 'Season $number',
  index: number,
  parentId: 'show-on-$serverId',
);

MediaItem episode(String serverId, {required int season, required int number, String? guid, int? viewOffsetMs}) =>
    testMediaItem(
      id: 's${season}e$number-on-$serverId',
      kind: MediaKind.episode,
      serverId: serverId,
      guid: guid,
      title: 'Episode $number',
      grandparentId: 'show-on-$serverId',
      grandparentTitle: 'Shared Show',
      parentIndex: season,
      index: number,
      durationMs: 10000,
      viewOffsetMs: viewOffsetMs,
    );

List<MediaCopy> copies(List<MediaItem> items) => [for (final item in items) MediaCopy(item, reachable: true)];

List<List<String>> keys(List<MergedItem> merged) => [
  for (final title in merged) [for (final copy in title.copies) copy.item.globalKey],
];

void main() {
  group('unionChildren', () {
    test('seasons one to two on one server and season three on another make three seasons in order', () {
      final merged = unionChildren(copies([season('friend', 3), season('own', 1), season('own', 2)]));

      expect([for (final title in merged) title.preferred.item.index], [1, 2, 3]);
      expect(keys(merged), [
        ['own:season-1-on-own'],
        ['own:season-2-on-own'],
        ['friend:season-3-on-friend'],
      ]);
    });

    test('a season held on both servers is one season whose preferred copy is the first given', () {
      final merged = unionChildren(copies([season('own', 2), season('friend', 2)]));

      expect(keys(merged), [
        ['own:season-2-on-own', 'friend:season-2-on-friend'],
      ]);
    });

    test('an episode held on both servers appears once with the furthest progress', () {
      final merged = unionChildren(
        copies([
          episode('own', season: 1, number: 1, viewOffsetMs: 1000),
          episode('own', season: 1, number: 2),
          episode('friend', season: 1, number: 1, viewOffsetMs: 6000),
        ]),
      );

      expect(keys(merged), [
        ['own:s1e1-on-own', 'friend:s1e1-on-friend'],
        ['own:s1e2-on-own'],
      ]);
      expect(merged.first.displayItem.viewOffsetMs, 6000);
      expect(merged.first.displayItem.globalKey, 'own:s1e1-on-own');
    });

    test('episodes numbered differently on each server still pair by a shared stable guid', () {
      final merged = unionChildren(
        copies([
          episode('own', season: 1, number: 1, guid: 'plex://episode/abc'),
          episode('friend', season: 1, number: 7, guid: 'plex://episode/abc'),
        ]),
      );

      expect(keys(merged), [
        ['own:s1e1-on-own', 'friend:s1e7-on-friend'],
      ]);
    });

    test('episodes only a friend holds slot into the season by episode number', () {
      final merged = unionChildren(
        copies([
          episode('own', season: 1, number: 1),
          episode('own', season: 1, number: 3),
          episode('friend', season: 1, number: 2),
          episode('friend', season: 1, number: 4),
        ]),
      );

      expect([for (final title in merged) title.preferred.item.index], [1, 2, 3, 4]);
      expect([for (final title in merged) title.preferred.serverId], ['own', 'friend', 'own', 'friend']);
    });

    test('an episode with no number and no stable guid stays on its own', () {
      final loose = testMediaItem(id: 'loose', kind: MediaKind.episode, serverId: 'friend', title: 'Loose');
      final merged = unionChildren(copies([episode('own', season: 1, number: 1), loose]));

      expect(keys(merged), [
        ['own:s1e1-on-own'],
        ['friend:loose'],
      ]);
    });
  });
}
