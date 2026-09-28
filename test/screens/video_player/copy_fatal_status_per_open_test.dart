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

  const copyAErrorLine = 'copy A demuxer gave up';

  Future<void> copyAThenCopyB(
    WidgetTester tester, {
    required String label,
    required int? copyBStatus,
    required Future<void> Function(CopyPlayback playback) expectCopyBFailure,
  }) async {
    final serverA = CopyClient('srv-a', 'Friend A');
    final serverB = CopyClient('srv-b', 'Friend B');
    final copyA = copyOf('srv-a', viewOffsetMs: 6000);
    final copyB = copyOf('srv-b', viewOffsetMs: 1000);

    await runCopyPlayback(
      tester,
      db: db,
      clients: [serverA, serverB],
      failingUrls: {serverA.streamUrl(copyA), serverB.streamUrl(copyB)},
      loggedHttpStatuses: {serverA.streamUrl(copyA): 500, serverB.streamUrl(copyB): ?copyBStatus},
      loggedErrorLines: {serverA.streamUrl(copyA): copyAErrorLine},
      launch: (context) => unawaited(
        VideoPlayerRoute(
          builder: (_) => VideoPlayerScreen(
            metadata: copyA,
            alternateCopies: [copyB],
            selectedQualityPreset: TranscodeQualityPreset.original,
          ),
        ).push(Navigator.of(context)),
      ),
      body: (playback) async {
        final offer = find.widgetWithText(OutlinedButton, t.messages.playFromServer(server: 'Friend B'));
        await pumpUntil(
          tester,
          () => offer.evaluate().isNotEmpty,
          describe: () => '$label: loadfiles=${playback.loadfileUrls}, copy A raised no failure view',
        );
        await tester.tap(offer);
        await pumpUntil(tester, () => playback.loadfileUrls.length == 2, describe: () => '${playback.loadfileUrls}');
        expect(playback.loadfileUrls, [serverA.streamUrl(copyA), serverB.streamUrl(copyB)], reason: label);
        await expectCopyBFailure(playback);
      },
    );
  }

  testWidgets('each copy failure is classified by the statuses its own open logged', (tester) async {
    final serverLimit = find.text(t.messages.serverLimitTitle);
    final genericFailure = find.textContaining(t.messages.playbackFailedDetail(error: ''));

    await copyAThenCopyB(
      tester,
      label: 'B fails with no status',
      copyBStatus: null,
      expectCopyBFailure: (playback) async {
        await pumpUntil(
          tester,
          () => serverLimit.evaluate().isNotEmpty || genericFailure.evaluate().isNotEmpty,
          describe: () => 'B fails with no status: neither the failure view nor a dialog is up',
        );
        await tester.pump();
        expect(serverLimit, findsNothing, reason: "copy A's 500 must not classify copy B's failure");
        expect(genericFailure, findsOneWidget);
        expect(
          find.textContaining(copyAErrorLine),
          findsNothing,
          reason: "copy B's failure message must not name copy A's last logged error",
        );
        expect(find.textContaining(t.messages.playFromServer(server: '')), findsNothing);
        expect(find.widgetWithText(FilledButton, t.common.retry), findsOneWidget);
      },
    );

    await copyAThenCopyB(
      tester,
      label: 'B logs its own 500',
      copyBStatus: 500,
      expectCopyBFailure: (playback) async {
        await pumpUntil(
          tester,
          () => serverLimit.evaluate().isNotEmpty || genericFailure.evaluate().isNotEmpty,
          describe: () => 'B logs its own 500: neither the failure view nor a dialog is up',
        );
        await tester.pump();
        expect(serverLimit, findsOneWidget, reason: "copy B's own 500 is still a server-limit error");
        expect(genericFailure, findsNothing);

        await tester.tap(find.text(t.common.close));
        await pumpUntil(
          tester,
          () => find.byType(VideoPlayerScreen).evaluate().isEmpty,
          describe: () => 'B logs its own 500: the player is still up after the dialog closed',
        );
      },
    );
  });
}
