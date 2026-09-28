import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/services/playback_source_chooser.dart';

import '../test_helpers/media_items.dart';

MediaCopy copy(String serverId, {int? progressMs, bool reachable = true}) => MediaCopy(
  testMediaItem(
    id: 'movie-$serverId',
    kind: MediaKind.movie,
    serverId: serverId,
    title: 'Shared Movie',
    durationMs: 10000,
    viewOffsetMs: progressMs,
  ),
  reachable: reachable,
);

List<String?> servers(List<MediaCopy> copies) => [for (final copy in copies) copy.serverId];

void main() {
  group('orderPlaybackCopies', () {
    test('an own-server copy plays first regardless of progress elsewhere', () {
      final ordered = orderPlaybackCopies(
        [copy('friend', progressMs: 9000), copy('own', progressMs: 1000)],
        ownedServerIds: {'own'},
      );

      expect(servers(ordered), ['own', 'friend']);
    });

    test('with no own copy, the furthest progress plays first', () {
      final ordered = orderPlaybackCopies([
        copy('friend-a', progressMs: 1000),
        copy('friend-b', progressMs: 6000),
        copy('friend-c'),
      ], ownedServerIds: const {});

      expect(servers(ordered), ['friend-b', 'friend-a', 'friend-c']);
    });

    test('several own copies are ordered by progress among themselves', () {
      final ordered = orderPlaybackCopies(
        [copy('own-a', progressMs: 1000), copy('friend', progressMs: 9000), copy('own-b', progressMs: 4000)],
        ownedServerIds: {'own-a', 'own-b'},
      );

      expect(servers(ordered), ['own-b', 'own-a', 'friend']);
    });

    test('with equal progress, the first reachable copy in server order plays', () {
      final ordered = orderPlaybackCopies([
        copy('first', reachable: false),
        copy('second'),
        copy('third'),
      ], ownedServerIds: const {});

      expect(servers(ordered), ['second', 'third']);
    });

    test('an unreachable own copy is skipped for a reachable one', () {
      final ordered = orderPlaybackCopies(
        [copy('own', progressMs: 9000, reachable: false), copy('friend', progressMs: 1000)],
        ownedServerIds: {'own'},
      );

      expect(servers(ordered), ['friend']);
    });

    test('no copies leaves nothing to play', () {
      expect(orderPlaybackCopies(const [], ownedServerIds: {'own'}), isEmpty);
    });
  });
}
