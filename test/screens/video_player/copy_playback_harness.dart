import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/media/media_source_info.dart';
import 'package:plezy/media/server_capabilities.dart';
import 'package:plezy/mpv/player/player_base.dart';
import 'package:plezy/providers/account_preferences_controller.dart';
import 'package:plezy/providers/companion_remote_provider.dart';
import 'package:plezy/providers/download_provider.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/providers/offline_mode_provider.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/providers/shader_provider.dart';
import 'package:plezy/screens/video_player_screen.dart';
import 'package:plezy/services/download_storage_service.dart';
import 'package:plezy/services/music/music_playback_service.dart';
import 'package:plezy/services/offline_watch_sync_service.dart';
import 'package:plezy/services/playback_coordinator.dart';
import 'package:plezy/services/playback_initialization_types.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/watch_together/providers/watch_together_provider.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/hdr_startup.dart';
import '../../test_helpers/io_fakes.dart';
import '../../test_helpers/media_items.dart';
import '../../test_helpers/mock_player_channels.dart';
import '../../test_helpers/multi_server_fixtures.dart';
import '../../test_helpers/playback_report_fakes.dart';
import '../../test_helpers/pump.dart';
import '../../test_helpers/stub_music_playback_service.dart';

MediaItem copyOf(String serverId, {required int viewOffsetMs}) => testMediaItem(
  id: 'movie-on-$serverId',
  serverId: serverId,
  title: 'Shared Movie',
  backend: MediaBackend.jellyfin,
  durationMs: 100000,
  viewOffsetMs: viewOffsetMs,
);

class CopyPlayback {
  final loadfileUrls = <String>[];
  final startWrites = <String>[];
}

Future<AppDatabase> setUpCopyPlayback() async {
  LocaleSettings.setLocaleSync(AppLocale.en);
  await initializeDateFormatting('en');
  final tmpRoot = await Directory.systemTemp.createTemp('copy_playback_test_');
  final previousPathProvider = PathProviderPlatform.instance;
  PathProviderPlatform.instance = FakePathProvider(tmpRoot);
  await installHdrStartupHarness();
  DownloadStorageService.resetForTesting();
  await DownloadStorageService.instance.initialize(SettingsService.instance);
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(() async {
    await db.close();
    DownloadStorageService.resetForTesting();
    SettingsService.resetForTesting();
    PathProviderPlatform.instance = previousPathProvider;
    if (await tmpRoot.exists()) await tmpRoot.delete(recursive: true);
  });
  return db;
}

Future<void> runCopyPlayback(
  WidgetTester tester, {
  required AppDatabase db,
  required List<CopyClient> clients,
  required Set<String> failingUrls,
  String? failureCause,
  Map<String, int> loggedHttpStatuses = const {},
  Map<String, String> loggedErrorLines = const {},
  required void Function(BuildContext context) launch,
  required Future<void> Function(CopyPlayback playback) body,
}) async {
  final multi = testMultiServer(clients: clients);
  final offlineWatch = OfflineWatchSyncService(database: db, serverManager: multi.manager);
  final accountPreferences = AccountPreferencesController();
  final downloads = _NoDownloads();
  final offlineMode = OfflineModeProvider(multi.manager);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const silentChannels = [
    MethodChannel('window_manager'),
    MethodChannel('com.edde746.os_media_controls/methods'),
    MethodChannel('com.edde746.os_media_controls/events'),
    MethodChannel('com.plezy/window_utils'),
    MethodChannel('com.plezy/pip'),
  ];
  for (final channel in silentChannels) {
    messenger.setMockMethodCallHandler(channel, (call) async => call.method.startsWith('is') ? false : null);
  }
  messenger.setMockMessageHandler(_wakelockToggleChannel, (message) async => _wakelockCodec.encodeMessage(<Object?>[]));
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    for (final channel in silentChannels) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    messenger.setMockMessageHandler(_wakelockToggleChannel, null);
    tester.view.reset();
    offlineWatch.dispose();
    accountPreferences.dispose();
    downloads.dispose();
    offlineMode.dispose();
  });

  final playback = CopyPlayback();
  await withMockPlayerChannels(
    methodChannelName: 'com.plezy/mpv_player',
    eventChannelName: 'com.plezy/mpv_player/events',
    methodHandler: (call) async {
      if (call.method == 'initialize') return true;
      if (call.method == 'setProperty' && (call.arguments as Map)['name'] == 'start') {
        playback.startWrites.add((call.arguments as Map)['value'].toString());
        return null;
      }
      if (call.method != 'command') return null;
      final args = (call.arguments as Map?)?['args'];
      if (args is! List || args.isEmpty || args.first != 'loadfile') return null;
      final url = args[1] as String;
      playback.loadfileUrls.add(url);
      final sourceId = playback.loadfileUrls.length;
      final player = tester.state<VideoPlayerScreenState>(find.byType(VideoPlayerScreen)).player! as PlayerBase;
      player.handlePlayerEvent('start-file', {'sourceId': sourceId});
      if (failingUrls.contains(url)) {
        final status = loggedHttpStatuses[url];
        if (status != null) {
          player.handlePlayerEvent('log-message', {
            'prefix': 'ffmpeg',
            'level': 'warn',
            'text': 'https: HTTP error $status Server Error',
          });
        }
        final errorLine = loggedErrorLines[url];
        if (errorLine != null) {
          player.handlePlayerEvent('log-message', {'prefix': 'ffmpeg', 'level': 'error', 'text': errorLine});
        }
        player.handlePlayerEvent('end-file', {
          'sourceId': sourceId,
          'reason': 4,
          'message': 'Failed to open $url',
          'cause': ?failureCause,
        });
      } else {
        player.handlePlayerEvent('file-loaded', {'sourceId': sourceId});
        player.handlePlayerEvent('playback-restart', {'sourceId': sourceId, 'positionSeconds': 0.0});
        player.handlePropertyChange('duration', 100.0, sourceId: sourceId);
        player.handlePropertyChange('pause', false, sourceId: sourceId);
      }
      return null;
    },
    testBody: () async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => PlaybackStateProvider()),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multi.provider),
            ChangeNotifierProvider<OfflineWatchSyncService>.value(value: offlineWatch),
            ChangeNotifierProvider<AccountPreferencesController>.value(value: accountPreferences),
            ChangeNotifierProvider<DownloadProvider>.value(value: downloads),
            ChangeNotifierProvider<OfflineModeProvider>.value(value: offlineMode),
            ChangeNotifierProvider(create: (_) => CompanionRemoteProvider()),
            ChangeNotifierProvider(create: (_) => WatchTogetherProvider()),
            ChangeNotifierProvider(create: (_) => ShaderProvider()),
            ChangeNotifierProvider<MusicPlaybackService>(create: (_) => StubMusicPlaybackService()),
            Provider<AppDatabase>.value(value: db),
          ],
          child: const MaterialApp(home: Scaffold(body: Text('Browse'))),
        ),
      );
      launch(tester.element(find.text('Browse')));
      await body(playback);

      var shutdownDone = false;
      final shutdown = PlaybackCoordinator.instance.shutdownVideo().whenComplete(() => shutdownDone = true);
      await pumpUntil(tester, () => shutdownDone);
      await shutdown;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}

class CopyClient with PlaybackReportRecorder implements MediaServerClient {
  CopyClient(this.id, this.name);

  final String id;
  final String name;
  final reports = <PlaybackReportCall>[];

  String streamUrl(MediaItem item) => 'https://$id.invalid/${item.id}';

  @override
  ServerId get serverId => ServerId(id);
  @override
  String get serverName => name;
  @override
  MediaBackend get backend => MediaBackend.jellyfin;
  @override
  ServerCapabilities get capabilities => ServerCapabilities.jellyfin;
  @override
  double get watchedThreshold => 0.9;
  @override
  bool get marksWatchedOnPlaybackStopped => true;
  @override
  Map<String, String> get streamHeaders => const {};

  @override
  Future<PlaybackInitializationResult> getPlaybackInitialization(PlaybackInitializationOptions options) async =>
      PlaybackInitializationResult(availableVersions: const [], videoUrl: streamUrl(options.metadata));

  @override
  Future<PlaybackExtras> fetchPlaybackExtras(
    String itemId, {
    String? introPattern,
    String? creditsPattern,
    bool forceChapterFallback = false,
    bool forceRefresh = false,
  }) async => PlaybackExtras(chapters: const [], markers: const []);

  @override
  Future<PlaybackExtras?> fetchPlaybackExtrasFromCacheOnly(
    String itemId, {
    String? introPattern,
    String? creditsPattern,
    bool forceChapterFallback = false,
  }) async => null;

  @override
  Future<void> onPlaybackReport(PlaybackReportCall call) async => reports.add(call);

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDownloads extends ChangeNotifier implements DownloadProvider {
  @override
  bool isDownloaded(String globalKey) => false;

  @override
  Future<DownloadedMediaItem?> getCompletedDownload(String globalKey) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _wakelockToggleChannel = 'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';

const _wakelockCodec = _PigeonListCodec();

class _PigeonListCodec extends StandardMessageCodec {
  const _PigeonListCodec();

  @override
  Object? readValueOfType(int type, ReadBuffer buffer) =>
      type >= 128 ? readValue(buffer) : super.readValueOfType(type, buffer);
}
