import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/mpv/models.dart';
import 'package:plezy/screens/video_player_screen.dart';
import 'package:plezy/utils/video_player_navigation.dart';

import '../../test_helpers/pump.dart';
import 'copy_playback_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() async => db = await setUpCopyPlayback());

  void Function(BuildContext) launchPlayer(MediaItem metadata, List<MediaItem> alternateCopies) =>
      (context) => unawaited(
        VideoPlayerRoute(
          builder: (_) => VideoPlayerScreen(
            metadata: metadata,
            alternateCopies: alternateCopies,
            selectedQualityPreset: TranscodeQualityPreset.original,
          ),
        ).push(Navigator.of(context)),
      );

  Future<void> offersTheOtherCopy(WidgetTester tester, String label, String cause, String dialogTitle) async {
    final serverA = CopyClient('srv-a', 'Friend A');
    final serverB = CopyClient('srv-b', 'Friend B');
    final failing = copyOf('srv-a', viewOffsetMs: 6000);
    final other = copyOf('srv-b', viewOffsetMs: 1000);

    await runCopyPlayback(
      tester,
      db: db,
      clients: [serverA, serverB],
      failingUrls: {serverA.streamUrl(failing)},
      failureCause: cause,
      launch: launchPlayer(failing, [other]),
      body: (playback) async {
        final offer = find.widgetWithText(OutlinedButton, t.messages.playFromServer(server: 'Friend B'));
        final dialog = find.text(dialogTitle);
        await pumpUntil(
          tester,
          () => offer.evaluate().isNotEmpty || dialog.evaluate().isNotEmpty,
          describe: () => '$label: loadfiles=${playback.loadfileUrls}, neither the failure view nor a dialog is up',
        );
        await tester.pump();
        expect(dialog, findsNothing, reason: '$label: a copy is left to try, so the server dialog must not show');
        expect(offer, findsOneWidget, reason: label);
        expect(find.widgetWithText(FilledButton, t.common.retry), findsOneWidget, reason: label);

        await tester.tap(offer);
        await pumpUntil(tester, () => playback.loadfileUrls.length == 2, describe: () => '${playback.loadfileUrls}');
        expect(playback.loadfileUrls, [serverA.streamUrl(failing), serverB.streamUrl(other)], reason: label);
        await pumpUntil(tester, () => offer.evaluate().isEmpty, describe: () => '$label: failure view still up');
        await pumpUntil(
          tester,
          () => serverB.reports.isNotEmpty,
          describe: () => '$label: the playing copy reported nothing',
        );
        expect(serverA.reports, isEmpty, reason: '$label: the copy that never played is sent no progress');
      },
    );
  }

  Future<void> showsItsDialog(WidgetTester tester, String label, String cause, String dialogTitle) async {
    final serverA = CopyClient('srv-a', 'Friend A');
    final failing = copyOf('srv-a', viewOffsetMs: 6000);

    await runCopyPlayback(
      tester,
      db: db,
      clients: [serverA],
      failingUrls: {serverA.streamUrl(failing)},
      failureCause: cause,
      launch: launchPlayer(failing, const []),
      body: (playback) async {
        await pumpUntil(
          tester,
          () => find.text(dialogTitle).evaluate().isNotEmpty,
          describe: () => '$label: loadfiles=${playback.loadfileUrls}, no server dialog',
        );
        expect(find.textContaining(t.messages.playFromServer(server: '')), findsNothing, reason: label);

        await tester.tap(find.text(t.common.close));
        await pumpUntil(
          tester,
          () => find.byType(VideoPlayerScreen).evaluate().isEmpty,
          describe: () => '$label: the player is still up after the dialog closed',
        );
        expect(find.text('Browse'), findsOneWidget, reason: label);
      },
    );
  }

  testWidgets('every server error class offers the other copies when any exist, and shows its dialog when none do', (
    tester,
  ) async {
    final errorClasses = [
      ('HTTP 500', PlayerError.serverHttp500, t.messages.serverLimitTitle),
      ('HTTP 404', PlayerError.serverHttp404, t.messages.mediaUnreadableTitle),
      ('HTTP 503', PlayerError.serverHttp503, t.messages.serverBusyTitle),
    ];
    for (final (label, cause, dialogTitle) in errorClasses) {
      await offersTheOtherCopy(tester, label, cause, dialogTitle);
      await showsItsDialog(tester, label, cause, dialogTitle);
    }
  });
}
