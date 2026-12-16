import 'dart:convert';
import 'dart:io';

import 'package:plezy_hub/hub_backup.dart';
import 'package:plezy_hub/hub_store.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('plezy-hub-backup-'));
  tearDown(() async => dir.delete(recursive: true));

  test('one backup a day, only when the channels changed, old ones pruned', () async {
    final store = HubStore(Directory('${dir.path}/docs'));
    await store.load();
    var now = DateTime(2026, 12, 16, 3);
    final backups = HubBackups(store, Directory('${dir.path}/backups'), keep: 2, now: () => now);

    // No channels yet: nothing to back up.
    expect(await backups.backUpIfDue(), isNull);

    await store.put('channels', [
      {'id': 'c1', 'name': 'Comedy', 'number': 105},
    ]);
    await store.put('playout/c1', {'cursor': 1});
    final first = await backups.backUpIfDue();
    expect(first!.uri.pathSegments.last, 'channels-2026-12-16.ztv.json');
    final json = jsonDecode(await first.readAsString()) as Map;
    expect(json['format'], 'ztv-channels');
    expect((json['channels'] as List).single['name'], 'Comedy');
    expect(json['hub']['playout']['c1'], {'cursor': 1});

    // The same day: not again.
    expect(await backups.backUpIfDue(), isNull);

    // The next day, unchanged: not again.
    now = DateTime(2026, 12, 17, 3);
    expect(await backups.backUpIfDue(), isNull);

    // Changed on two more days: three backups made, two kept.
    await store.put('channels', [
      {'id': 'c1', 'name': 'Comedy Central', 'number': 105},
    ]);
    expect(await backups.backUpIfDue(), isNotNull);
    now = DateTime(2026, 12, 18, 3);
    await store.put('channels', [
      {'id': 'c1', 'name': 'Laughs', 'number': 105},
    ]);
    expect(await backups.backUpIfDue(), isNotNull);
    expect([for (final f in await backups.list()) f.uri.pathSegments.last], [
      'channels-2026-12-18.ztv.json',
      'channels-2026-12-17.ztv.json',
    ]);
  });

  test('only backup file names are served', () {
    expect(isBackupName('channels-2026-12-16.ztv.json'), isTrue);
    expect(isBackupName('../docs/channels.json'), isFalse);
    expect(isBackupName('channels-2026-12-16.ztv.json.tmp'), isFalse);
  });
}
