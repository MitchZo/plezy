import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/providers/discover_provider.dart';
import 'package:plezy/providers/hidden_libraries_provider.dart';
import 'package:plezy/providers/libraries_provider.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/services/data_aggregation_service.dart';
import 'package:plezy/services/multi_server_manager.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/plex_client.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/shelves/shelf_composer.dart';
import 'package:plezy/utils/platform_detector.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';
import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

Map<String, Object?> _movie(
  String id, {
  required String title,
  String genre = 'Horror',
  String contentRating = 'R',
  String? guid,
  String? imdb,
  double? userRating,
}) => {
  'ratingKey': id,
  'key': '/library/metadata/$id',
  'type': 'movie',
  'title': title,
  'guid': guid ?? 'plex://movie/$id',
  'Guid': [
    if (imdb != null) {'id': 'imdb://$imdb'},
  ],
  'Genre': [
    {'tag': genre},
  ],
  'contentRating': contentRating,
  'userRating': ?userRating,
};

class _Server {
  _Server(this.id, this.movies);

  final String id;
  List<Map<String, Object?>> movies;
  final List<Uri> requests = [];
  Future<void>? catalogueGate;

  late final PlexClient client = testPlexClient(serverId: ServerId(id), serverName: id, handler: _handle);

  int get catalogueRequests => requests.where((uri) => uri.path.endsWith('/all')).length;

  Future<http.Response> _handle(http.Request request) async {
    requests.add(request.url);
    switch (request.url.path) {
      case '/library/sections':
        return jsonResponse({
          'MediaContainer': {
            'Directory': [
              {'key': '1', 'type': 'movie', 'title': 'Movies'},
              {'key': '2', 'type': 'show', 'title': 'TV Shows'},
              {'key': '3', 'type': 'artist', 'title': 'Music'},
            ],
          },
        });
      case '/library/sections/1/all':
        await catalogueGate;
        return jsonResponse({
          'MediaContainer': {'librarySectionID': 1, 'Metadata': movies},
        });
      case '/library/sections/2/all':
        await catalogueGate;
        return jsonResponse({
          'MediaContainer': {'librarySectionID': 2, 'Metadata': const []},
        });
    }
    return jsonResponse({'MediaContainer': const {}});
  }
}

class _Manager extends MultiServerManager {
  final Set<ServerId> borrowed = {};

  @override
  bool isBorrowedServer(ServerId serverId) => borrowed.contains(serverId);
}

class _HomeAggregation extends DataAggregationService {
  _HomeAggregation(super.serverManager);

  @override
  Future<OnDeckAggregationResult> getOnDeckFromAllServers({
    int? limit,
    Set<String>? hiddenLibraryKeys,
    Set<String>? serverIds,
  }) async => (
    titles: const <MergedItem>[],
    observedItems: const <ObservedRow>[],
    succeededServerIds: const {'server-1'},
    cancelledServerIds: const <String>{},
    failedServerIds: const <String>{},
  );

  @override
  Future<HubAggregationResult> getHubsFromAllServers({
    int? limit,
    Set<String>? hiddenLibraryKeys,
    bool useGlobalHubs = true,
    bool includePlaybackHubs = true,
    Set<String>? serverIds,
  }) async => (
    hubs: [
      MediaHub(
        id: '/hubs/home/recentlyAdded',
        identifier: 'home.movies.recent',
        title: 'Recently Added Movies',
        type: 'movie',
        items: [
          testMediaItem(
            id: 'recent-1',
            backend: MediaBackend.plex,
            kind: MediaKind.movie,
            title: 'Recent',
            serverId: 'server-1',
          ),
        ],
        size: 1,
        serverId: 'server-1',
        serverName: 'server-1',
      ),
    ],
    observedItems: const <ObservedRow>[],
    succeededServerIds: const {'server-1'},
    cancelledServerIds: const <String>{},
    failedServerIds: const <String>{},
  );
}

const _recentTitle = 'Recently Added Movies';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Server own;
  late _Server friend;
  late _Manager manager;
  late MultiServerProvider multiServer;
  late HiddenLibrariesProvider hiddenLibraries;
  late LibrariesProvider libraries;
  late DateTime currentTime;
  final providers = <DiscoverProvider>[];

  DiscoverProvider build({int seed = 1, DateTime Function()? now, Future<List<FriendLikes>> Function()? friendLikes}) {
    final provider = DiscoverProvider(
      multiServer,
      hiddenLibraries,
      libraries,
      profileId: 'profile-a',
      isProfileBinding: () => false,
      now: now ?? () => currentTime,
      syncSystemShelf: (_, _) async {},
      profileName: () => 'Robin',
      shelfSeed: seed,
      friendLikes: friendLikes,
    );
    providers.add(provider);
    return provider;
  }

  List<String> titles(DiscoverProvider provider) => [for (final hub in provider.hubs) hub.title];

  MediaHub shelf(DiscoverProvider provider, String title) => provider.hubs.singleWhere((hub) => hub.title == title);

  List<String> itemIds(MediaHub hub) => [for (final item in hub.items) item.globalKey];

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    PlexApiCache.initialize(db);
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    TvDetectionService.debugSetAppleTVOverride(true);
    currentTime = DateTime(2026, 9, 28, 17);

    own = _Server('server-1', [
      _movie('h1', title: 'Halloween Night', guid: 'plex://movie/h1', imdb: 'tt0000001'),
      for (var i = 2; i <= 8; i++) _movie('h$i', title: 'Horror $i'),
      for (var i = 1; i <= 6; i++)
        _movie('f$i', title: 'Family $i', genre: 'Comedy', contentRating: 'PG', userRating: 9),
    ]);
    friend = _Server('server-2', [
      _movie('x1', title: 'Halloween Night', guid: 'com.plexapp.agents.imdb://tt0000001?lang=en'),
      _movie('x2', title: 'Friend Horror'),
    ]);
    manager = _Manager()
      ..debugRegisterClientForTesting(own.client)
      ..debugRegisterClientForTesting(friend.client);
    multiServer = MultiServerProvider(manager, _HomeAggregation(manager));
    hiddenLibraries = HiddenLibrariesProvider();
    await hiddenLibraries.ensureInitialized();
    libraries = LibrariesProvider();
  });

  tearDown(() async {
    for (final provider in providers) {
      provider.dispose();
    }
    providers.clear();
    libraries.dispose();
    hiddenLibraries.dispose();
    multiServer.dispose();
    own.client.close();
    friend.client.close();
    TvDetectionService.debugSetAppleTVOverride(null);
    await db.close();
  });

  test('in-season and time-of-day shelves sit above the Plex hubs, in shelf order', () async {
    final provider = build();
    await provider.load();
    await settle();

    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', _recentTitle]);
    final spookies = shelf(provider, 'Spookies');
    expect(spookies.identifier, 'shelf.spookies');
    expect(spookies.serverId, isNull);
    expect(spookies.serverName, isNull);
  });

  test('Home shows the Plex hubs before any shelf query returns, then the shelves fill in', () async {
    final gate = Completer<void>();
    own.catalogueGate = gate.future;
    friend.catalogueGate = gate.future;
    final provider = build();

    await provider.load();
    await settle();
    expect(titles(provider), [_recentTitle]);
    expect(provider.areHubsLoading, isFalse);

    gate.complete();
    await settle();
    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', _recentTitle]);
  });

  test('two servers holding the same title put one card on the shelf', () async {
    final provider = build();
    await provider.load();
    await settle();

    final spookies = shelf(provider, 'Spookies');
    expect(spookies.items.where((item) => item.title == 'Halloween Night'), hasLength(1));
    expect(spookies.items.map((item) => item.title).toSet(), {
      'Halloween Night',
      for (var i = 2; i <= 8; i++) 'Horror $i',
      'Friend Horror',
    });
    expect(own.catalogueRequests, 2);
    expect(friend.catalogueRequests, 2);
  });

  test('a new launch seed reorders a shuffled shelf; reloading Home does not', () async {
    final first = build(seed: 1);
    await first.load();
    await settle();
    final firstOrder = itemIds(shelf(first, 'Spookies'));

    await first.load();
    await settle();
    expect(itemIds(shelf(first, 'Spookies')), firstOrder);
    expect(own.catalogueRequests, 2, reason: 'shelf content holds for the life of the launch');

    final relaunched = build(seed: 2);
    await relaunched.load();
    await settle();
    expect(itemIds(shelf(relaunched, 'Spookies')), isNot(firstOrder));
    expect(itemIds(shelf(relaunched, 'Spookies')).toSet(), firstOrder.toSet());
  });

  test('titles from a borrowed server stay off Liked and keep their seasonal place', () async {
    friend.movies = [
      _movie('x1', title: 'Halloween Night', guid: 'com.plexapp.agents.imdb://tt0000001?lang=en'),
      _movie('x2', title: 'Friend Horror', userRating: 9),
    ];
    manager.borrowed.add(ServerId('server-2'));
    final provider = build();
    await provider.load();
    await settle();

    expect(itemIds(shelf(provider, 'Spookies')), contains('server-2:x2'));
    expect(itemIds(shelf(provider, 'Robin Liked')), isNot(contains('server-2:x2')));
  });

  test('a server that drops takes its titles off the shelves without a refetch', () async {
    final provider = build();
    await provider.load();
    await settle();
    expect(itemIds(shelf(provider, 'Spookies')), contains('server-2:x2'));

    manager.updateServerStatus(ServerId('server-2'), false);
    await settle();

    expect(itemIds(shelf(provider, 'Spookies')), isNot(contains('server-2:x2')));
    expect(friend.catalogueRequests, 2);
  });

  DiscoverProvider buildWithClockAt(DateTime start) {
    final elapsed = Stopwatch()..start();
    return build(now: () => start.add(elapsed.elapsed));
  }

  test('Family Movie Night appears at 16:00 without a reload', () async {
    final provider = buildWithClockAt(DateTime(2026, 9, 28, 15, 59, 59));
    await provider.load();
    await settle();
    expect(titles(provider), ['Spookies', 'Robin Liked', _recentTitle]);

    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', _recentTitle]);
  });

  test('Family Movie Night leaves at 19:00 without a reload', () async {
    final provider = buildWithClockAt(DateTime(2026, 9, 28, 18, 59, 59));
    await provider.load();
    await settle();
    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', _recentTitle]);

    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(titles(provider), ['Spookies', 'Robin Liked', _recentTitle]);
  });

  test('other platforms show no shelves and query no catalogue', () async {
    TvDetectionService.debugSetAppleTVOverride(false);
    final provider = build();
    await provider.load();
    await settle();

    expect(titles(provider), [_recentTitle]);
    expect(own.requests, isEmpty);
    expect(friend.requests, isEmpty);
  });

  test("a friend's likes add a shelf after the profile's, from any server, once the community call returns", () async {
    final likes = Completer<List<FriendLikes>>();
    friend.movies = [for (var i = 1; i <= 5; i++) _movie('x$i', title: 'Friend Pick $i', genre: 'Drama')];
    manager.borrowed.add(ServerId('server-2'));
    final provider = build(friendLikes: () => likes.future);
    await provider.load();
    await settle();

    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', _recentTitle]);
    final catalogueRequests = own.catalogueRequests;

    likes.complete([
      FriendLikes(name: 'Sam', likedIds: {'x1', 'x2', 'x3', 'x4', 'x5', 'h2'}),
      FriendLikes(name: 'Kim', likedIds: {'x1'}),
    ]);
    await settle();

    expect(titles(provider), ['Spookies', 'Family Movie Night', 'Robin Liked', 'Sam Liked', _recentTitle]);
    expect(
      itemIds(shelf(provider, 'Sam Liked')),
      unorderedEquals([for (var i = 1; i <= 5; i++) 'server-2:x$i', 'server-1:h2']),
    );
    expect(own.catalogueRequests, catalogueRequests);
  });
}
