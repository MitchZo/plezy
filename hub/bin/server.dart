/// Plezy channel hub: one shared set of virtual channels, their schedules and
/// lineups for every TV in the house.
///
/// Settings, from the environment:
/// - `PORT` (default 32700)
/// - `DATA_DIR` (default /data): where documents are kept
/// - `PLEZY_HUB_TOKEN` (optional): a shared secret the apps must send
library;

import 'dart:async';
import 'dart:io';

import 'package:plezy_hub/hub_server.dart';
import 'package:plezy_hub/hub_store.dart';

Future<void> main() async {
  final env = Platform.environment;
  final port = int.tryParse(env['PORT'] ?? '') ?? 32700;
  final dataDir = env['DATA_DIR'] ?? '/data';
  final token = env['PLEZY_HUB_TOKEN'];

  final store = HubStore(Directory('$dataDir/docs'));
  await store.load();
  final server = await HubServer(store, token: token).listen(port);
  stdout.writeln(
    'plezy-hub: listening on port ${server.port}, ${store.count} documents at revision ${store.rev} in $dataDir',
  );

  // Docker stops containers with SIGTERM.
  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    signal.watch().listen((_) async {
      stdout.writeln('plezy-hub: stopping');
      await server.close(force: true);
      exit(0);
    });
  }
}
