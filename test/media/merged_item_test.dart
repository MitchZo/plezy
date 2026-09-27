import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/utils/external_ids.dart';
import '../test_helpers/media_items.dart';

MediaItem movie(
  String serverId,
  String id, {
  String title = 'Shared Movie',
  String? guid,
  int? viewOffsetMs,
  int? viewCount,
  String? artPath,
}) => testMediaItem(
  id: id,
  kind: MediaKind.movie,
  serverId: serverId,
  title: title,
  guid: guid,
  durationMs: 10000,
  viewOffsetMs: viewOffsetMs,
  viewCount: viewCount,
  artPath: artPath,
);

MediaItem episode(String serverId, String id, {required int season, required int number, int? viewOffsetMs}) =>
    testMediaItem(
      id: id,
      kind: MediaKind.episode,
      serverId: serverId,
      title: 'Episode $number',
      grandparentId: 'show-$serverId',
      grandparentTitle: 'Shared Show',
      parentIndex: season,
      index: number,
      durationMs: 10000,
      viewOffsetMs: viewOffsetMs,
    );

MediaCopy copy(MediaItem item) => MediaCopy(item, reachable: true);

List<String> ids(MergedItem merged) => [for (final copy in merged.copies) copy.item.globalKey];

void main() {
  group('mergeCopies', () {
    test('two copies of one title on two servers collapse into one merged item', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a')), copy(movie('s2', 'b'))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
      );

      expect(merged, hasLength(1));
      expect(ids(merged.single), ['s1:a', 's2:b']);
      expect(merged.single.identityKeys, isNotEmpty);
    });

    const identities = <String, (String?, ExternalIds)>{
      'plex guid': ('plex://movie/5d776', ExternalIds()),
      'imdb': (null, ExternalIds(imdb: 'tt0133093')),
      'tmdb': (null, ExternalIds(tmdb: 603)),
      'tvdb': (null, ExternalIds(tvdb: 169)),
      'anidb': (null, ExternalIds(anidb: 42)),
    };
    for (final MapEntry(key: kind, value: (guid, externalIds)) in identities.entries) {
      test('copies sharing only a $kind id are one title', () {
        final merged = mergeCopies(
          [copy(movie('s1', 'a', guid: guid)), copy(movie('s2', 'b', guid: guid))],
          externalIds: {'s1:a': externalIds, 's2:b': externalIds},
        );

        expect(merged, hasLength(1));
        expect(ids(merged.single), ['s1:a', 's2:b']);
      });
    }

    test('imdb ids match regardless of case and padding', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a')), copy(movie('s2', 'b'))],
        externalIds: {'s1:a': const ExternalIds(imdb: 'tt0133093'), 's2:b': const ExternalIds(imdb: ' TT0133093 ')},
      );

      expect(merged, hasLength(1));
    });

    test('titles are grouped after trimming, lowercasing and collapsing spaces', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a', title: 'The Matrix')), copy(movie('s2', 'b', title: '  the   MATRIX '))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
      );

      expect(merged, hasLength(1));
    });

    test('a shared id does not merge titles that differ after normalising', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a', title: 'The Matrix')), copy(movie('s2', 'b', title: 'Matrix, The'))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
      );

      expect(merged.map(ids), [
        ['s1:a'],
        ['s2:b'],
      ]);
    });

    test('same-titled items with no GUID or external id pass through as single copies', () {
      final merged = mergeCopies([copy(movie('s1', 'a')), copy(movie('s2', 'b'))]);

      expect(merged.map(ids), [
        ['s1:a'],
        ['s2:b'],
      ]);
      expect(merged.map((m) => m.identityKeys), everyElement(isEmpty));
    });

    for (final guid in ['com.plexapp.agents.none://1', 'local-guid-without-scheme']) {
      test('a shared guid "$guid" is not an identity', () {
        final merged = mergeCopies([copy(movie('s1', 'a', guid: guid)), copy(movie('s2', 'b', guid: guid))]);

        expect(merged, hasLength(2));
      });
    }

    test('same-titled items with different ids stay apart', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a')), copy(movie('s2', 'b'))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 604)},
      );

      expect(merged, hasLength(2));
    });

    test('a merged item holds the slot of its first copy', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a')), copy(movie('s1', 'x', title: 'Other')), copy(movie('s2', 'b'))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
      );

      expect(merged.map(ids), [
        ['s1:a', 's2:b'],
        ['s1:x'],
      ]);
    });

    test('the copy last played on this device is preferred and keeps the slot', () {
      final merged = mergeCopies(
        [copy(movie('s1', 'a')), copy(movie('s1', 'x', title: 'Other')), copy(movie('s2', 'b'))],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
        lastPlayed: {'s2:b': 999},
      );

      expect(merged.map(ids), [
        ['s2:b', 's1:a'],
        ['s1:x'],
      ]);
    });

    test('a play recorded against the series prefers that copy of the episode', () {
      final merged = mergeCopies(
        [
          copy(episode('s1', 'e1', season: 1, number: 3)),
          copy(episode('s2', 'e2', season: 1, number: 3)),
        ],
        externalIds: {'s1:e1': const ExternalIds(tvdb: 169), 's2:e2': const ExternalIds(tvdb: 169)},
        lastPlayed: {'s2:show-s2': 999},
      );

      expect(merged.single.preferred.item.globalKey, 's2:e2');
    });

    test('episodes of one show become one item whose copies are only the preferred episode', () {
      final merged = mergeCopies(
        [
          copy(episode('s1', 'e1', season: 1, number: 3, viewOffsetMs: 100)),
          copy(episode('s2', 'e2', season: 1, number: 2, viewOffsetMs: 900)),
          copy(episode('s3', 'e3', season: 1, number: 3, viewOffsetMs: 500)),
        ],
        externalIds: {
          's1:e1': const ExternalIds(tvdb: 169),
          's2:e2': const ExternalIds(tvdb: 169),
          's3:e3': const ExternalIds(tvdb: 169),
        },
      );

      expect(merged.map(ids), [
        ['s1:e1', 's3:e3'],
      ]);
      expect(merged.single.progressMs, 500);
    });

    test('copies keep the reachability they were built with', () {
      final merged = mergeCopies(
        [MediaCopy(movie('s1', 'a'), reachable: true), MediaCopy(movie('s2', 'b'), reachable: false)],
        externalIds: {'s1:a': const ExternalIds(tmdb: 603), 's2:b': const ExternalIds(tmdb: 603)},
      );

      expect([for (final copy in merged.single.copies) copy.reachable], [true, false]);
    });
  });

  group('MergedItem', () {
    test('progress is the furthest of the copies', () {
      final merged = MergedItem(
        copy(movie('s1', 'a', viewOffsetMs: 1000)),
        others: [copy(movie('s2', 'b', viewOffsetMs: 6000)), copy(movie('s3', 'c'))],
      );

      expect(merged.progressMs, 6000);
      expect(merged.displayItem.viewOffsetMs, 6000);
    });

    test('is watched when any copy is watched', () {
      final merged = MergedItem(copy(movie('s1', 'a', viewCount: 0)), others: [copy(movie('s2', 'b', viewCount: 1))]);

      expect(merged.isWatched, isTrue);
      expect(merged.displayItem.isWatched, isTrue);
    });

    test('is unwatched when no copy is watched', () {
      final merged = MergedItem(copy(movie('s1', 'a')), others: [copy(movie('s2', 'b', viewCount: 0))]);

      expect(merged.isWatched, isFalse);
      expect(merged.displayItem.isWatched, isFalse);
    });

    test('art and metadata come from the preferred copy', () {
      final merged = MergedItem(
        copy(movie('s1', 'a', title: 'Preferred', artPath: '/art/a')),
        others: [copy(movie('s2', 'b', title: 'Other', artPath: '/art/b', viewOffsetMs: 6000))],
      );

      expect(merged.displayItem.globalKey, 's1:a');
      expect(merged.displayItem.title, 'Preferred');
      expect(merged.displayItem.artPath, '/art/a');
    });

    test('a single copy displays as its own item', () {
      final item = movie('s1', 'a', viewOffsetMs: 1000);

      expect(identical(MergedItem(copy(item)).displayItem, item), isTrue);
    });
  });
}
