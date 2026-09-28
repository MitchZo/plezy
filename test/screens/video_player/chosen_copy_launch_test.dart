import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/merged_item.dart';
import 'package:plezy/utils/video_player_navigation.dart';

import '../../test_helpers/pump.dart';
import 'copy_playback_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() async => db = await setUpCopyPlayback());

  testWidgets('with no own copy, playing a merged title opens the furthest copy at its position', (tester) async {
    final nearer = CopyClient('srv-near', 'Friend Near');
    final further = CopyClient('srv-far', 'Friend Far');
    final nearerCopy = copyOf('srv-near', viewOffsetMs: 1000);
    final furtherCopy = copyOf('srv-far', viewOffsetMs: 6000);
    final title = MergedItem(MediaCopy(nearerCopy, reachable: true), others: [MediaCopy(furtherCopy, reachable: true)]);

    await runCopyPlayback(
      tester,
      db: db,
      clients: [nearer, further],
      failingUrls: const {},
      launch: (context) => unawaited(navigateToChosenCopy(context, title)),
      body: (playback) async {
        await pumpUntil(tester, () => playback.loadfileUrls.isNotEmpty, describe: () => 'nothing opened');
        expect(playback.loadfileUrls, [further.streamUrl(furtherCopy)]);
        expect(playback.startWrites, ['6.0']);
        await pumpUntil(tester, () => further.reports.isNotEmpty, describe: () => 'the playing copy reported nothing');
        expect(nearer.reports, isEmpty);
      },
    );
  });
}
