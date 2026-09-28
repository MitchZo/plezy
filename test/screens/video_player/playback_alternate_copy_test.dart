import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/screens/video_player_screen.dart';
import 'package:plezy/utils/video_player_navigation.dart';

import '../../test_helpers/pump.dart';
import 'copy_playback_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() async => db = await setUpCopyPlayback());

  testWidgets('a copy that fails to start offers the other copies, and picking one plays it on its own server', (
    tester,
  ) async {
    final serverA = CopyClient('srv-a', 'Friend A');
    final serverB = CopyClient('srv-b', 'Friend B');
    final failing = copyOf('srv-a', viewOffsetMs: 6000);
    final other = copyOf('srv-b', viewOffsetMs: 1000);

    await runCopyPlayback(
      tester,
      db: db,
      clients: [serverA, serverB],
      failingUrls: {serverA.streamUrl(failing)},
      launch: (context) => unawaited(
        VideoPlayerRoute(
          builder: (_) => VideoPlayerScreen(
            metadata: failing,
            alternateCopies: [other],
            selectedQualityPreset: TranscodeQualityPreset.original,
          ),
        ).push(Navigator.of(context)),
      ),
      body: (playback) async {
        final offer = find.widgetWithText(OutlinedButton, t.messages.playFromServer(server: 'Friend B'));
        await pumpUntil(
          tester,
          () => offer.evaluate().isNotEmpty,
          describe: () => 'loadfiles=${playback.loadfileUrls}, the failure view offers no other copy',
        );
        expect(find.widgetWithText(FilledButton, t.common.retry), findsOneWidget);
        expect(find.widgetWithText(OutlinedButton, t.messages.playFromServer(server: 'Friend A')), findsNothing);

        await tester.tap(offer);
        await pumpUntil(tester, () => playback.loadfileUrls.length == 2, describe: () => '${playback.loadfileUrls}');
        expect(playback.loadfileUrls, [serverA.streamUrl(failing), serverB.streamUrl(other)]);
        expect(playback.startWrites.last, '1.0', reason: 'the picked copy resumes at its own progress');
        await pumpUntil(tester, () => offer.evaluate().isEmpty, describe: () => 'failure view still up');
        await pumpUntil(tester, () => serverB.reports.isNotEmpty, describe: () => 'the playing copy reported nothing');
        expect(serverA.reports, isEmpty, reason: 'the copy that never played is sent no progress');
      },
    );
  });
}
