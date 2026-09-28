import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/screens/video_player_screen.dart';
import 'package:plezy/utils/video_player_navigation.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/media_items.dart';
import '../../test_helpers/pump.dart';
import 'copy_playback_harness.dart';

MediaItem _episodeOn(String serverId, int number, {int? viewOffsetMs}) => testMediaItem(
  id: 'e$number-on-$serverId',
  backend: MediaBackend.jellyfin,
  kind: MediaKind.episode,
  serverId: serverId,
  title: 'Episode $number',
  index: number,
  parentIndex: 1,
  parentId: 'season-on-$serverId',
  grandparentId: 'show-on-$serverId',
  grandparentTitle: 'Shared Show',
  durationMs: 100000,
  viewOffsetMs: viewOffsetMs,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() async => db = await setUpCopyPlayback());

  testWidgets('the player keeps the merged season queue so Play Next reaches an episode only a friend holds', (
    tester,
  ) async {
    final own = CopyClient('srv-own', 'Own');
    final friend = CopyClient('srv-friend', 'Friend');
    final pilotOwn = _episodeOn('srv-own', 1, viewOffsetMs: 1000);
    final pilotFriend = _episodeOn('srv-friend', 1, viewOffsetMs: 6000);
    final second = _episodeOn('srv-friend', 2);
    final pilot = MergedItem(MediaCopy(pilotOwn, reachable: true), others: [MediaCopy(pilotFriend, reachable: true)]);
    final next = MergedItem(MediaCopy(second, reachable: true));

    await runCopyPlayback(
      tester,
      db: db,
      clients: [own, friend],
      failingUrls: const {},
      launch: (context) => unawaited(navigateToChosenCopy(context, pilot, season: [pilot, next])),
      body: (playback) async {
        await pumpUntil(tester, () => playback.loadfileUrls.isNotEmpty, describe: () => 'nothing opened');
        expect(playback.loadfileUrls, [friend.streamUrl(pilotFriend)]);
        await tester.pump();

        final playbackState = tester.element(find.byType(VideoPlayerScreen)).read<PlaybackStateProvider>();
        expect(playbackState.isQueueActive, isTrue);
        final result = await playbackState.getNextEpisode(pilotFriend.id);
        expect(result.item, same(second));
      },
    );
  });
}
