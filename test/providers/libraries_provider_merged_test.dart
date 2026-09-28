import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/library_change_event.dart';
import 'package:plezy/media/library_filter_result.dart';
import 'package:plezy/media/library_query.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_filter.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/media/media_sort.dart';
import 'package:plezy/media/merged_library.dart';
import 'package:plezy/providers/libraries_provider.dart';
import 'package:plezy/services/multi_server_manager.dart';
import 'package:plezy/services/plex_client.dart';
import 'package:plezy/utils/active_client_scope.dart';
import 'package:plezy/utils/library_content_notifier.dart';
import 'package:plezy/utils/media_server_http_client.dart';
import 'package:plezy/utils/platform_detector.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';

MediaLibrary _library(String serverId, String id, String title, MediaKind kind) =>
    MediaLibrary(id: id, backend: MediaBackend.plex, title: title, kind: kind, serverId: serverId, serverName: 'Server $serverId');

MediaItem _movie(String serverId, String id, String title, {required int year, bool watched = false}) => testMediaItem(
  id: id,
  title: title,
  guid: 'plex://movie/${title.toLowerCase()}',
  year: year,
  viewCount: watched ? 1 : null,
  serverId: serverId,
);

void main() {
  setUp(() {
    resetSharedPreferencesForTest();
    TvDetectionService.debugSetAppleTVOverride(true);
  });
  tearDown(() => TvDetectionService.debugSetAppleTVOverride(null));

  _PlexServer server1() => _PlexServer(
    's1',
    libraries: [
      _library('s1', '1', 'Movies', MediaKind.movie),
      _library('s1', '2', 'TV Shows', MediaKind.show),
      _library('s1', '3', 'Music', MediaKind.artist),
    ],
    items: {
      '1': [_movie('s1', 'a1', 'Alien', year: 1979, watched: true), _movie('s1', 'h1', 'Heat', year: 1995)],
    },
    genres: {'10': 'Action', '11': 'Drama'},
    genreOf: {
      'h1': {'10'},
      'a1': {'11'},
    },
  );

  _PlexServer server2() => _PlexServer(
    's2',
    libraries: [_library('s2', '1', 'Films', MediaKind.movie), _library('s2', '4', 'Series', MediaKind.show)],
    items: {
      '1': [_movie('s2', 'a2', 'Alien', year: 1979), _movie('s2', 'u2', 'Up', year: 2009)],
    },
    genres: {'77': 'Action'},
    genreOf: {
      'u2': {'77'},
    },
  );

  _PlexServer server3() => _PlexServer(
    's3',
    libraries: [_library('s3', '7', 'Movies', MediaKind.movie), _library('s3', '8', 'Photos', MediaKind.photo)],
    items: {
      '7': [_movie('s3', 'h3', 'Heat', year: 1995), _movie('s3', 'b3', 'Brick', year: 2005)],
    },
    genres: {'90': 'Comedy'},
    genreOf: {
      'b3': {'90'},
    },
  );

  late MultiServerManager manager;

  Future<LibrariesProvider> loaded(List<_PlexServer> online) async {
    final servers = testMultiServer(clients: online);
    manager = servers.manager;
    final provider = LibrariesProvider(multiServer: servers.provider);
    addTearDown(provider.dispose);
    provider.initialize(servers.provider.aggregationService);
    await provider.loadLibraries();
    return provider;
  }

  MergedLibrary moviesOf(LibrariesProvider provider) =>
      provider.libraries.whereType<MergedLibrary>().singleWhere((library) => library.kind == MediaKind.movie);

  List<String?> titles(LibraryPage<MediaItem> page) => [for (final item in page.items) item.title];

  group('merge by type on tvOS', () {
    test('three servers with movie libraries show a single Movies entry', () async {
      final provider = await loaded([server1(), server2(), server3()]);

      expect(provider.libraries.map((library) => library.title), ['Movies', 'TV Shows', 'Music', 'Photos']);
      final movies = moviesOf(provider);
      expect(movies.members.map((library) => library.globalKey), ['s1:1', 's2:1', 's3:7']);
      expect(movies.serverId, isNull);
      expect(movies.serverName, isNull);
      final shows = provider.libraries[1] as MergedLibrary;
      expect(shows.members.map((library) => library.globalKey), ['s1:2', 's2:4']);
      expect(provider.libraries[2].globalKey, 's1:3', reason: 'a type held by one library keeps that library');
      expect(provider.serverLibraries, hasLength(7));
    });

    test('off tvOS every server library stays its own entry', () async {
      TvDetectionService.debugSetAppleTVOverride(false);
      final provider = await loaded([server1(), server2(), server3()]);

      expect(provider.libraries, hasLength(7));
      expect(provider.libraries.whereType<MergedLibrary>(), isEmpty);
    });

    test('reordering merged entries keeps the order and persists server library keys', () async {
      final provider = await loaded([server1(), server2(), server3()]);
      final current = provider.libraries;

      await provider.updateLibraryOrder([current[2], current[0], current[3], current[1]]);

      expect(provider.libraries.map((library) => library.title), ['Music', 'Movies', 'Photos', 'TV Shows']);
      expect(provider.serverLibraries.map((library) => library.globalKey), [
        's1:3',
        's1:1',
        's2:1',
        's3:7',
        's3:8',
        's1:2',
        's2:4',
      ]);
    });

    test('a push event on any member marks the merged library stale', () async {
      final provider = await loaded([server1(), server2(), server3()]);
      final movies = moviesOf(provider);
      final event = LibraryChangeEvent(serverId: ServerId('s2'), libraryIds: const {'1'}, itemsAdded: true);
      final before = provider.libraryContentEpoch(movies.globalKey);

      LibraryContentNotifier().notifyChanged(event);
      await pumpEventQueue();

      expect(provider.libraryContentEpoch(movies.globalKey), before + 1);
      expect(provider.eventTargetsLibrary(event, movies), isTrue);
    });
  });

  group('browsing a merged library', () {
    test('lists each title once, with unwatched and year applied across all copies', () async {
      final provider = await loaded([server1(), server2(), server3()]);
      final movies = moviesOf(provider);

      final page = await provider.mergedBrowser.fetchPage(
        movies,
        const LibraryQuery(
          sort: LibrarySort(field: 'year'),
          filters: [LibraryFilter(field: MediaFilterField.unwatched, values: ['1'])],
          limit: 10,
        ),
      );

      expect(titles(page), ['Up', 'Brick', 'Heat'], reason: 'Alien is watched on one copy, so it is watched');
      expect(page.totalCount, 3);
    });

    test('lists each title once and pages through the sorted union', () async {
      final provider = await loaded([server1(), server2(), server3()]);
      final movies = moviesOf(provider);
      const query = LibraryQuery(sort: LibrarySort(field: 'year', direction: LibrarySortDirection.ascending));

      final first = await provider.mergedBrowser.fetchPage(movies, query.copyWith(limit: 2));
      final second = await provider.mergedBrowser.fetchPage(movies, query.copyWith(offset: 2, limit: 2));

      expect(titles(first), ['Alien', 'Heat']);
      expect(titles(second), ['Brick', 'Up']);
      expect(first.totalCount, 4);
      expect(second.offset, 2);
    });

    test('a genre filter reaches every server by the value title', () async {
      final s2 = server2();
      final s3 = server3();
      final provider = await loaded([server1(), s2, s3]);
      final movies = moviesOf(provider);

      final page = await provider.mergedBrowser.fetchPage(
        movies,
        const LibraryQuery(
          sort: LibrarySort(field: 'titleSort', direction: LibrarySortDirection.ascending),
          filters: [LibraryFilter(field: 'genre', values: ['10'])],
        ),
      );

      expect(titles(page), ['Heat', 'Up']);
      expect(s2.queries.last.filters.single.values, ['77']);
      expect(s3.queries, isEmpty, reason: 'a server without the genre cannot match it');
    });

    test('titles whose only copy is on a server that went unreachable are dropped', () async {
      final s3 = server3();
      final provider = await loaded([server1(), server2(), s3]);
      final movies = moviesOf(provider);
      manager.debugRegisterClientForTesting(s3, online: false);

      final page = await provider.mergedBrowser.fetchPage(
        movies,
        const LibraryQuery(sort: LibrarySort(field: 'titleSort', direction: LibrarySortDirection.ascending)),
      );

      expect(titles(page), ['Alien', 'Heat', 'Up']);
    });
  });
}

class _PlexServer implements PlexClient {
  _PlexServer(
    String id, {
    required this.libraries,
    required this.items,
    required this.genres,
    required this.genreOf,
  }) : serverId = ServerId(id),
       profileScopeId = buildPlexProfileScopeId(serverId: ServerId(id), profileId: 'profile');

  @override
  final ServerId serverId;
  @override
  PlexProfileScopeId profileScopeId;
  @override
  String get serverName => 'Server $serverId';

  final List<MediaLibrary> libraries;
  final Map<String, List<MediaItem>> items;
  final Map<String, String> genres;
  final Map<String, Set<String>> genreOf;
  final List<LibraryQuery> queries = [];

  @override
  Future<List<MediaLibrary>> fetchLibraries() async => libraries;

  @override
  Future<List<MediaSort>> fetchSortOptions(String libraryId, {String? libraryType}) async => [
    const MediaSort(key: 'titleSort', title: 'Title'),
    const MediaSort(key: 'year', title: 'Year'),
  ];

  @override
  Future<LibraryFilterResult> fetchLibraryFiltersWithValues(String libraryId, {MediaKind? libraryKind}) async =>
      LibraryFilterResult(
        filters: [
          MediaFilter(filter: 'unwatched', filterType: MediaFilterType.boolean, key: '', title: 'Unwatched', type: 'filter'),
          MediaFilter(
            filter: 'genre',
            filterType: MediaFilterType.tag,
            key: '/library/sections/$libraryId/genre',
            title: 'Genre',
            type: 'filter',
          ),
        ],
        cachedValues: const {},
      );

  @override
  Future<List<MediaFilterValue>> getFilterValues(String filterKey) async => [
    for (final entry in genres.entries) MediaFilterValue(key: entry.key, title: entry.value),
  ];

  @override
  Future<LibraryPage<MediaItem>> fetchLibraryPagedContent(
    String libraryId, {
    required LibraryQuery query,
    MediaKind? libraryKind,
    AbortController? abort,
  }) async {
    queries.add(query);
    var rows = [...?items[libraryId]];
    for (final clause in query.filters) {
      rows = switch (clause.field) {
        'unwatched' => [for (final row in rows) if (!row.isWatched) row],
        'genre' => [
          for (final row in rows)
            if (clause.values.any((value) => genreOf[row.id]?.contains(value) ?? false)) row,
        ],
        _ => rows,
      };
    }
    final sort = query.sort;
    if (sort != null) {
      int compare(MediaItem a, MediaItem b) =>
          sort.field == 'year' ? (a.year ?? 0).compareTo(b.year ?? 0) : (a.title ?? '').compareTo(b.title ?? '');
      rows.sort(sort.direction == LibrarySortDirection.descending ? (a, b) => compare(b, a) : compare);
    }
    final page = rows.skip(query.offset).take(query.limit).toList();
    return LibraryPage(items: page, totalCount: rows.length, offset: query.offset);
  }

  @override
  void close() {}

  @override
  Future<void> closeGracefully({Duration drainTimeout = Duration.zero}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
