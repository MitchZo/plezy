/// Plezy channel hub: one shared set of virtual channels, their schedules and
/// lineups for every TV in the house.
///
/// Settings, from the environment:
/// - `PORT` (default 32700)
/// - `DATA_DIR` (default /data): where documents are kept
/// - `PLEZY_HUB_TOKEN` (optional): a shared secret the apps must send
/// - `BACKUP_DIR` (default `DATA_DIR`/backups): where nightly channel
///   backups are written
/// - `BACKUP_KEEP` (default 30): how many backups are kept
/// - `BUGS_DIR` (default `DATA_DIR`/bugs): the channel bugs (SVG or PNG
///   logos) the TVs can put in a corner of a channel's picture
library;

import 'dart:async';
import 'dart:io';

import 'package:plezy_hub/hub_backup.dart';
import 'package:plezy_hub/hub_bugs.dart';
import 'package:plezy_hub/hub_server.dart';
import 'package:plezy_hub/hub_store.dart';

Future<void> main() async {
  final env = Platform.environment;
  final port = int.tryParse(env['PORT'] ?? '') ?? 32700;
  final dataDir = env['DATA_DIR'] ?? '/data';
  final token = env['PLEZY_HUB_TOKEN'];

  final store = HubStore(Directory('$dataDir/docs'));
  await store.load();
  final backups = HubBackups(
    store,
    Directory(env['BACKUP_DIR'] ?? '$dataDir/backups'),
    keep: int.tryParse(env['BACKUP_KEEP'] ?? '') ?? 30,
  )..start();
  final bugs = HubBugs(Directory(env['BUGS_DIR'] ?? '$dataDir/bugs'));
  await bugs.directory.create(recursive: true);
  final server = await HubServer(store, token: token, backups: backups, bugs: bugs).listen(port);
  stdout.writeln(
    'plezy-hub: listening on port ${server.port}, ${store.count} documents at revision ${store.rev} in $dataDir',
  );

  // Docker stops containers with SIGTERM.
  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    signal.watch().listen((_) async {
      stdout.writeln('plezy-hub: stopping');
      backups.stop();
      await server.close(force: true);
      exit(0);
    });
  }
}
