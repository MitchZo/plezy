import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/library_query.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/media/media_source_info.dart';
import 'package:plezy/media/server_capabilities.dart';
import 'package:plezy/providers/download_provider.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/screens/media_detail_screen.dart';
import 'package:plezy/services/download_manager_service.dart';
import 'package:plezy/services/download_storage_service.dart';
import 'package:plezy/services/jellyfin_api_cache.dart';
import 'package:plezy/services/offline_watch_sync_service.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/utils/external_ids.dart';
import 'package:plezy/utils/media_server_http_client.dart';
import 'package:plezy/utils/platform_detector.dart';
import 'package:plezy/utils/video_player_navigation.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:plezy/widgets/media_card.dart';
import 'package:plezy/widgets/media_progress_bar.dart';
import 'package:plezy/widgets/tv_browse_rail.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/paged_fakes.dart';
import '../test_helpers/prefs.dart';
import '../test_helpers/profile_navigation.dart';

const _own = 'own';
const _friend = 'friend';

MediaItem _show(String serverId) => testMediaItem(
  id: 'show-on-$serverId',
  backend: MediaBackend.jellyfin,
  kind: MediaKind.show,
  title: 'Shared Show',
  serverId: serverId,
  serverName: '$serverId-server-name',
  libraryTitle: '$serverId-library-name',
);

MediaItem _season(String serverId, int number) => testMediaItem(
  id: 'season-$number-on-$serverId',
  backend: MediaBackend.jellyfin,
  kind: MediaKind.season,
  title: 'Season $number',
  index: number,
  parentId: 'show-on-$serverId',
  serverId: serverId,
);

MediaItem _episode(String serverId, {required int season, required int number, required String title, int? viewOffsetMs}) =>
    testMediaItem(
      id: 's${season}e$number-on-$serverId',
      backend: MediaBackend.jellyfin,
      kind: MediaKind.episode,
      title: title,
      index: number,
      parentId: 'season-$season-on-$serverId',
      parentIndex: season,
      grandparentId: 'show-on-$serverId',
      grandparentTitle: 'Shared Show',
      serverId: serverId,
      durationMs: 10000,
      viewOffsetMs: viewOffsetMs,
    );

MediaItem _movie(String serverId, {int? viewOffsetMs, int? viewCount}) => testMediaItem(
  id: 'movie-on-$serverId',
  backend: MediaBackend.jellyfin,
  kind: MediaKind.movie,
  title: 'Shared Movie',
  serverId: serverId,
  serverName: '$serverId-server-name',
  libraryTitle: '$serverId-library-name',
  durationMs: 10000,
  viewOffsetMs: viewOffsetMs,
  viewCount: viewCount,
);

({_CopyServer own, _CopyServer friend}) _showServers() {
  final own = _CopyServer(
    _own,
    title: _show(_own),
    children: {
      'show-on-own': [_season(_own, 1), _season(_own, 2)],
      'season-1-on-own': [
        _episode(_own, season: 1, number: 1, title: 'Pilot', viewOffsetMs: 1000),
        _episode(_own, season: 1, number: 2, title: 'Second'),
      ],
      'season-2-on-own': [_episode(_own, season: 2, number: 1, title: 'Return')],
    },
  );
  final friend = _CopyServer(
    _friend,
    title: _show(_friend),
    children: {
      'show-on-friend': [_season(_friend, 1), _season(_friend, 3)],
      'season-1-on-friend': [
        _episode(_friend, season: 1, number: 1, title: 'Pilot', viewOffsetMs: 6000),
        _episode(_friend, season: 1, number: 3, title: 'Third'),
      ],
      'season-3-on-friend': [_episode(_friend, season: 3, number: 1, title: 'Finale')],
    },
  );
  return (own: own, friend: friend);
}

Future<PlaybackStateProvider> _pumpDetail(
  WidgetTester tester, {
  required MediaItem metadata,
  required List<_CopyServer> servers,
}) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final database = AppDatabase.forTesting(NativeDatabase.memory());
  PlexApiCache.initialize(database);
  JellyfinApiCache.initialize(database);
  final multi = testMultiServer(clients: servers);
  final offlineWatch = OfflineWatchSyncService(database: database, serverManager: multi.manager);
  final downloadManager = DownloadManagerService(
    database: database,
    storageService: DownloadStorageService.instance,
    clientResolver: (serverId, {clientScopeId}) => null,
  )..recoveryFuture = Future<void>.value();
  final downloadProvider = DownloadProvider.forTesting(downloadManager: downloadManager, database: database);
  await downloadProvider.ensureInitialized();
  final playbackState = PlaybackStateProvider();
  addTearDown(() async {
    playbackState.dispose();
    downloadProvider.dispose();
    downloadManager.dispose();
    offlineWatch.dispose();
    await database.close();
  });

  await tester.pumpWidget(
    TranslationProvider(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<MultiServerProvider>.value(value: multi.provider),
          ChangeNotifierProvider<DownloadProvider>.value(value: downloadProvider),
          ChangeNotifierProvider<OfflineWatchSyncService>.value(value: offlineWatch),
          ChangeNotifierProvider<PlaybackStateProvider>.value(value: playbackState),
        ],
        child: MaterialApp(
          navigatorObservers: [_PopPlayerObserver()],
          theme: monoTheme(dark: true),
          home: withProfileNavigationScope(
            child: SizedBox(width: 1280, height: 720, child: MediaDetailScreen(metadata: metadata)),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
  await tester.pump(const Duration(milliseconds: 200));
  return playbackState;
}

Finder _card(String title) => find.ancestor(of: find.text(title), matching: find.byType(MediaCard));

List<MediaHub> _railHubs(WidgetTester tester) => tester.widget<TvBrowseRail>(find.byType(TvBrowseRail)).hubs;

List<String> _seasonTitles(WidgetTester tester) => [
  for (final hub in _railHubs(tester))
    if (hub.title.startsWith('Season')) hub.title,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    TvDetectionService.debugSetAppleTVOverride(true);
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  tearDown(() => TvDetectionService.debugSetAppleTVOverride(null));

  testWidgets('a show with seasons one to two on one server and season three on a friend shows all three', (
    tester,
  ) async {
    final servers = _showServers();
    await _pumpDetail(tester, metadata: _show(_own), servers: [servers.own, servers.friend]);

    expect(_seasonTitles(tester), ['Season 1', 'Season 2', 'Season 3']);
  });

  testWidgets('opened from the friend copy the show still shows every season once', (tester) async {
    final servers = _showServers();
    await _pumpDetail(tester, metadata: _show(_friend), servers: [servers.own, servers.friend]);

    expect(_seasonTitles(tester), ['Season 1', 'Season 2', 'Season 3']);
  });

  testWidgets('an episode held on both servers appears once with the furthest progress', (tester) async {
    final servers = _showServers();
    await _pumpDetail(tester, metadata: _show(_own), servers: [servers.own, servers.friend]);

    final seasonOne = _railHubs(tester).firstWhere((hub) => hub.title == 'Season 1');
    expect([for (final item in seasonOne.items) item.title], ['Pilot', 'Second', 'Third']);
    expect(_card('Pilot'), findsOneWidget);
    final progress = tester.widget<MediaProgressBar>(
      find.descendant(of: _card('Pilot'), matching: find.byType(MediaProgressBar)),
    );
    expect(progress.viewOffset, 6000);
  });

  testWidgets('no server or library name appears on the merged page', (tester) async {
    final servers = _showServers();
    await _pumpDetail(tester, metadata: _show(_own), servers: [servers.own, servers.friend]);

    expect(find.textContaining('server-name'), findsNothing);
    expect(find.textContaining('library-name'), findsNothing);
  });

  testWidgets('an episode plays from its own preferred copy and Play Next walks the merged season', (tester) async {
    final servers = _showServers();
    final playbackState = await _pumpDetail(tester, metadata: _show(_own), servers: [servers.own, servers.friend]);

    tester.state<TvBrowseRailState>(find.byType(TvBrowseRail)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(playbackState.currentQueueItem?.globalKey, 'friend:s1e1-on-friend');
    expect([for (final item in playbackState.loadedItems) item.globalKey], [
      'friend:s1e1-on-friend',
      'own:s1e2-on-own',
      'friend:s1e3-on-friend',
    ]);
    final next = await playbackState.getNextEpisode('s1e1-on-friend');
    expect(next.item?.globalKey, 'own:s1e2-on-own');
  });

  testWidgets('a movie on two servers shows the furthest progress and is watched when any copy is', (tester) async {
    final own = _CopyServer(_own, title: _movie(_own));
    final friend = _CopyServer(_friend, title: _movie(_friend, viewOffsetMs: 6000));
    await _pumpDetail(tester, metadata: _movie(_own), servers: [own, friend]);

    expect(find.byWidgetPredicate((widget) => widget is AppIcon && widget.icon == Symbols.resume_rounded), findsOneWidget);
    expect(find.byTooltip(t.tooltips.markAsWatched), findsOneWidget);
  });

  testWidgets('a movie watched on the friend copy shows as watched', (tester) async {
    final own = _CopyServer(_own, title: _movie(_own));
    final friend = _CopyServer(_friend, title: _movie(_friend, viewCount: 1));
    await _pumpDetail(tester, metadata: _movie(_own), servers: [own, friend]);

    expect(find.byTooltip(t.tooltips.markAsUnwatched), findsOneWidget);
  });
}

class _CopyServer implements MediaServerClient {
  _CopyServer(this.id, {required this.title, this.children = const {}});

  final String id;
  final MediaItem title;
  final Map<String, List<MediaItem>> children;

  MediaItem? _find(String itemId) =>
      itemId == title.id ? title : children.values.expand((items) => items).where((item) => item.id == itemId).firstOrNull;

  @override
  ServerId get serverId => ServerId(id);

  @override
  String? get serverName => '$id-server-name';

  @override
  MediaBackend get backend => MediaBackend.jellyfin;

  @override
  ServerCapabilities get capabilities => ServerCapabilities.jellyfin;

  @override
  Future<({MediaItem? item, MediaItem? onDeckEpisode})> fetchItemWithOnDeck(
    String itemId, {
    void Function(MediaItem item)? onItemReady,
  }) async {
    final item = _find(itemId);
    if (item != null) onItemReady?.call(item);
    return (item: item, onDeckEpisode: null);
  }

  @override
  Future<MediaItem?> fetchItem(String itemId) async => _find(itemId);

  @override
  Future<ExternalIds> fetchExternalIds(String itemId) async => const ExternalIds(tvdb: 81189);

  @override
  Future<List<MediaItem>?> findByExternalIds(
    ExternalIds ids, {
    required MediaKind kind,
    List<String> titles = const [],
    int? year,
    String? plexGuid,
    ExternalSeasonRef? season,
  }) async => ids.tvdb == 81189 && kind == title.kind ? [title] : const [];

  @override
  Future<List<MediaItem>> fetchChildren(String parentId) async => children[parentId] ?? const [];

  @override
  Future<LibraryPage<MediaItem>> fetchChildrenPage(
    String parentId, {
    int? start,
    int? size,
    AbortController? abort,
  }) async => fakeLibraryPage(children[parentId] ?? const <MediaItem>[], start: start, size: size);

  @override
  Future<MediaSourceInfo?> fetchCachedMediaSourceInfo(
    String itemId, {
    int mediaIndex = 0,
    String? mediaSourceId,
    String? preferredVersionSignature,
  }) async => null;

  @override
  Future<List<MediaHub>> fetchRelatedHubs(String itemId, {int count = 10}) async => const [];

  @override
  String thumbnailUrl(String? path, {int? width, int? height, bool cover = true}) => '';

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PopPlayerObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route.settings.name == kVideoPlayerRouteName) scheduleMicrotask(() => navigator?.pop());
  }
}
