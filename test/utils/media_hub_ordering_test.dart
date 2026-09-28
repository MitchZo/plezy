import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/utils/media_hub_ordering.dart';
import '../test_helpers/media_items.dart';

const Object _defaultServerId = Object();

MediaLibrary _library(String id, {ServerId? serverId}) {
  return MediaLibrary(
    id: id,
    backend: MediaBackend.plex,
    title: 'Library $id',
    kind: MediaKind.movie,
    serverId: serverId ?? ServerId('server'),
  );
}

MediaItem _item(String id, {String? libraryId, Object? serverId = _defaultServerId}) {
  return testMediaItem(
    id: id,
    backend: MediaBackend.plex,
    kind: MediaKind.movie,
    libraryId: libraryId,
    serverId: identical(serverId, _defaultServerId) ? ServerId('server') : serverId as ServerId?,
  );
}

MediaHub _hub(String id, {String? libraryId, Object? serverId = _defaultServerId, List<MediaItem> items = const []}) {
  return MediaHub(
    id: id,
    title: id,
    type: 'movie',
    libraryId: libraryId,
    serverId: identical(serverId, _defaultServerId) ? ServerId('server') : serverId as ServerId?,
    items: items,
  );
}

MediaHub _serverHub(String serverId, String identifier, String title, List<MediaItem> items, {String type = 'movie'}) {
  return MediaHub(
    id: '/hubs/home/recentlyAdded?server=$serverId&identifier=$identifier',
    identifier: identifier,
    title: title,
    type: type,
    serverId: serverId,
    items: items,
  );
}

MediaItem _movie(String serverId, String id, String title, int addedAt, {String? guid}) {
  return testMediaItem(id: id, title: title, guid: guid, addedAt: addedAt, serverId: serverId);
}

List<MediaHub> _merge(List<MediaHub> hubs) =>
    mergeHubRows(hubs, reachableServerIds: {for (final hub in hubs) hub.serverId!});

void main() {
  group('mergeHubRows', () {
    test('same-titled hubs with different identifiers fold into one row, newest first, deduped by title', () {
      final rows = _merge([
        _serverHub('plex-1', 'movie.recentlyadded.1', 'Recently Added in Movies', [
          _movie('plex-1', 'a-shared', 'Shared Movie', 100, guid: 'plex://movie/shared'),
          _movie('plex-1', 'a-older', 'Older Movie', 50),
        ]),
        _serverHub('plex-2', 'movie.recentlyadded.3', ' recently added in  movies ', [
          _movie('plex-2', 'b-shared', 'Shared Movie', 300, guid: 'plex://movie/shared'),
          _movie('plex-2', 'b-middle', 'Middle Movie', 200),
        ]),
      ]);

      expect(rows.map((row) => row.title), ['Recently Added in Movies']);
      expect(rows.single.items.map((item) => item.title), ['Shared Movie', 'Middle Movie', 'Older Movie']);
    });

    test('hubs whose titles or types differ stay separate rows', () {
      final rows = _merge([
        _serverHub('plex-1', 'movie.recentlyadded.1', 'Recently Added in Movies', [
          _movie('plex-1', 'a', 'Grown-up Movie', 100),
        ]),
        _serverHub('plex-2', 'movie.recentlyadded.4', 'Recently Added in Kids', [
          _movie('plex-2', 'b', 'Kids Movie', 200),
        ]),
        _serverHub('plex-2', 'tv.recentlyadded.5', 'Recently Added in Movies', type: 'show', [
          _movie('plex-2', 'c', 'Odd Show', 300),
        ]),
      ]);

      expect(rows.map((row) => row.title), [
        'Recently Added in Movies',
        'Recently Added in Kids',
        'Recently Added in Movies',
      ]);
      expect(rows.map((row) => row.items.single.title), ['Grown-up Movie', 'Kids Movie', 'Odd Show']);
    });
  });

  group('sortMediaHubsByLibraryOrder', () {
    test('sorts explicit library hubs by library order', () {
      final hubs = [_hub('movies', libraryId: '1'), _hub('anime', libraryId: '3'), _hub('shows', libraryId: '2')];

      final changed = sortMediaHubsByLibraryOrder(hubs, [_library('3'), _library('1'), _library('2')]);

      expect(changed, isTrue);
      expect(hubs.map((hub) => hub.id), ['anime', 'movies', 'shows']);
    });

    test('uses item library ids for promoted hubs', () {
      final hubs = [
        _hub('recent-movies', items: [_item('movie', libraryId: '1')]),
        _hub('recent-tv', items: [_item('episode', libraryId: '2')]),
      ];

      final changed = sortMediaHubsByLibraryOrder(hubs, [_library('2'), _library('1')]);

      expect(changed, isTrue);
      expect(hubs.map((hub) => hub.id), ['recent-tv', 'recent-movies']);
    });

    test('uses the earliest ordered item library within mixed hubs', () {
      final hubs = [
        _hub('later', items: [_item('later', libraryId: '3')]),
        _hub(
          'mixed',
          items: [
            _item('last', libraryId: '4'),
            _item('first', libraryId: '1'),
          ],
        ),
      ];

      final changed = sortMediaHubsByLibraryOrder(hubs, [_library('1'), _library('3'), _library('4')]);

      expect(changed, isTrue);
      expect(hubs.map((hub) => hub.id), ['mixed', 'later']);
    });

    test('keeps equal and unknown hubs stable after known libraries', () {
      final hubs = [
        _hub('unknown-a'),
        _hub('second-a', libraryId: '2'),
        _hub('unknown-b', serverId: null, items: [_item('missing-server', libraryId: '1', serverId: null)]),
        _hub('first', libraryId: '1'),
        _hub('second-b', libraryId: '2'),
      ];

      final changed = sortMediaHubsByLibraryOrder(hubs, [_library('1'), _library('2')]);

      expect(changed, isTrue);
      expect(hubs.map((hub) => hub.id), ['first', 'second-a', 'second-b', 'unknown-a', 'unknown-b']);
    });

    test('returns false when the current order is already correct', () {
      final hubs = [_hub('first', libraryId: '1'), _hub('second', libraryId: '2')];

      final changed = sortMediaHubsByLibraryOrder(hubs, [_library('1'), _library('2')]);

      expect(changed, isFalse);
      expect(hubs.map((hub) => hub.id), ['first', 'second']);
    });
  });
}
