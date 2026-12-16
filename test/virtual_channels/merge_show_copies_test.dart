import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';

import '../test_helpers/media_items.dart';

void main() {
  MediaItem episode(String serverId, int season, int number) => testMediaItem(
    id: '$serverId-$season-$number',
    serverId: serverId,
    kind: MediaKind.episode,
    title: 'S$season E$number',
    grandparentTitle: 'Frasier',
    parentIndex: season,
    index: number,
  );

  test('a show split across servers airs whole', () {
    final first = [for (var s = 1; s <= 3; s++) episode('home', s, 1)];
    final rest = [for (var s = 4; s <= 7; s++) episode('cabin', s, 1)];
    final merged = mergeShowCopies([first, rest]);
    expect([for (final e in merged) e.parentIndex], [1, 2, 3, 4, 5, 6, 7]);
  });

  test("the show's own server wins where both have an episode", () {
    final merged = mergeShowCopies([
      [episode('home', 3, 1)],
      [episode('cabin', 3, 1), episode('cabin', 4, 1)],
    ]);
    expect([for (final e in merged) e.serverId], ['home', 'cabin']);
  });

  test('titles match across servers whatever the punctuation', () {
    expect(normalizedTitle("Bob's Burgers"), normalizedTitle('Bobs Burgers'));
    expect(normalizedTitle('Mr. Robot'), 'mr robot');
  });
}
