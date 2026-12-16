import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_role.dart';
import 'package:plezy/virtual_channels/channel_files.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/lineup_snapshot.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_service.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

MediaItem episode(String id) =>
    testMediaItem(id: id, title: id, kind: MediaKind.episode, durationMs: 30 * 60000, serverId: 'srv');

class ScriptedResolver extends LineupResolver {
  ScriptedResolver() : super(clients: () => const {});

  /// What the next resolve returns, or throws when null.
  List<MediaItem>? next = [];
  int calls = 0;
  int inFlight = 0;
  int mostAtOnce = 0;
  Completer<void>? hold;

  @override
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async {
    calls++;
    inFlight++;
    if (inFlight > mostAtOnce) mostAtOnce = inFlight;
    try {
      await hold?.future;
      final result = next;
      if (result == null) throw const SocketException('server away');
      return result;
    } finally {
      inFlight--;
    }
  }
}

VirtualChannel channel(String id) => VirtualChannel(
  id: id,
  number: 100,
  name: id,
  lineup: ContentPool(sources: [ShowSource(serverId: 'srv', showId: id, title: id)]),
);

void main() {
  late Directory dir;
  late ChannelFiles files;

  setUp(() async {
    resetSharedPreferencesForTest();
    dir = await Directory.systemTemp.createTemp('channels');
    files = ChannelFiles(root: () async => dir);
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('a kept item leaves out what channels never use, and reads back', () {
    final item = testMediaItem(
      id: 'm1',
      title: 'Airplane!',
      genres: const ['Comedy'],
      roles: const [MediaRole(tag: 'Leslie Nielsen')],
      raw: const {'huge': 'response'},
    );
    final json = compactItemJson(item);
    expect(json.containsKey('raw'), isFalse);
    expect(json.containsKey('roles'), isFalse);
    final back = MediaItem.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>);
    expect(back.title, 'Airplane!');
    expect(back.genres, ['Comedy']);
  });

  group('files', () {
    test('write, read and delete', () async {
      expect(await files.write('store/a.json', 'hello'), isTrue);
      expect(await files.read('store/a.json'), 'hello');
      await files.delete('store/a.json');
      expect(await files.read('store/a.json'), isNull);
    });

    test('names that would leave the folder are refused', () async {
      expect(await files.write('../escape.json', 'x'), isFalse);
      expect(await files.read('../escape.json'), isNull);
    });

    test('without a folder, reads find nothing and writes report failure', () async {
      final none = ChannelFiles(root: () async => throw const FileSystemException('no folder'));
      expect(await none.write('a.json', 'x'), isFalse);
      expect(await none.read('a.json'), isNull);
    });
  });

  group('store', () {
    test('channel lists live in files, and older ones move out of preferences', () async {
      final prefs = await SharedPreferences.getInstance();
      final legacy = jsonEncode([channel('c1').toJson()]);
      await prefs.setString('virtual_channels.v1.p1', legacy);

      final store = VirtualChannelStore(files: files);
      final channels = await store.load('p1');
      expect(channels.single.id, 'c1');
      expect(prefs.containsKey('virtual_channels.v1.p1'), isFalse);

      await store.save('p1', [channel('c1'), channel('c2')]);
      expect(prefs.containsKey('virtual_channels.v1.p1'), isFalse);
      expect((await VirtualChannelStore(files: files).load('p1')).map((c) => c.id), ['c1', 'c2']);
    });

    test('where files cannot be written, preferences still work', () async {
      final none = ChannelFiles(root: () async => throw const FileSystemException('no folder'));
      final store = VirtualChannelStore(files: none);
      await store.save('p1', [channel('c1')]);
      expect((await store.load('p1')).single.id, 'c1');
    });
  });

  group('lineups', () {
    var now = DateTime.utc(2026, 12, 16, 20);
    late ScriptedResolver resolver;
    VirtualChannelService service({int loads = 3}) => VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(files: files),
      lineupTtl: const Duration(hours: 6),
      now: () => now,
      maxServerLoads: loads,
    );

    setUp(() {
      now = DateTime.utc(2026, 12, 16, 20);
      resolver = ScriptedResolver()..next = [episode('A'), episode('B')];
    });

    /// The copy is saved without being waited for: wait for its file.
    Future<void> savedLineupWritten() async {
      final lineups = Directory('${dir.path}/lineups');
      for (var i = 0; i < 100; i++) {
        if (await lineups.exists() && await lineups.list().any((f) => f.path.endsWith('.json'))) return;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('the lineup was never saved');
    }

    Future<Set<String>> keysOn(VirtualChannelService s, VirtualChannel c) async {
      final run = await s.run('p1', c);
      return {for (final p in run.run.programs.take(4)) p.entry.key};
    }

    test('an old lineup shows at once while a fresh one loads', () async {
      final s = service();
      await s.run('p1', channel('c1'));
      resolver.next = [episode('C')];
      now = now.add(const Duration(hours: 7));

      expect(await keysOn(s, channel('c1')), isNot(contains(episode('C').globalKey)));
      await pumpEventQueue();
      expect(resolver.calls, 2);
      expect(await keysOn(s, channel('c1')), {episode('C').globalKey});
    });

    test('when the servers fail, the last lineup stays on', () async {
      final s = service();
      await s.run('p1', channel('c1'));
      resolver.next = null;
      now = now.add(const Duration(days: 30));
      expect(await keysOn(s, channel('c1')), isNotEmpty);
    });

    test('an empty answer where there were items keeps the last lineup', () async {
      final s = service();
      await s.run('p1', channel('c1'));
      resolver.next = [];
      now = now.add(const Duration(days: 30));
      expect(await keysOn(s, channel('c1')), isNotEmpty);
    });

    test("after a restart, this TV's saved copy is used while the servers are away", () async {
      await service().run('p1', channel('c1'));
      await savedLineupWritten();
      resolver.next = null;
      now = now.add(const Duration(hours: 1));
      expect(await keysOn(service(), channel('c1')), isNotEmpty);
    });

    test('only a few lineups load from the servers at once', () async {
      resolver.hold = Completer<void>();
      final s = service(loads: 2);
      final runs = [for (var i = 0; i < 6; i++) s.run('p1', channel('c$i'))];
      await pumpEventQueue();
      expect(resolver.mostAtOnce, 2);
      resolver.hold!.complete();
      await Future.wait(runs);
      expect(resolver.calls, 6);
      expect(resolver.mostAtOnce, 2);
    });
  });
}
