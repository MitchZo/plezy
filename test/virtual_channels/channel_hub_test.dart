import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/hub/channel_hub.dart';
import 'package:plezy/virtual_channels/hub/hub_client.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';

import '../test_helpers/prefs.dart';

VirtualChannel channel(String id, int number) => VirtualChannel(
  id: id,
  number: number,
  name: 'Channel $number',
  lineup: const ContentPool(sources: [MovieRuleSource(MovieRule(genres: ['Action']))]),
);

/// An in-memory hub that behaves like the real one.
class FakeHub implements HubTransport {
  final Map<String, HubDoc> docs = {};
  int rev = 0;
  bool down = false;

  @override
  String get address => '192.168.1.5';

  void _check() {
    if (down) throw const HubUnavailable('down');
  }

  @override
  Future<bool> ping() async => !down;

  @override
  Future<HubDoc?> get(String path) async {
    _check();
    return docs[path];
  }

  @override
  Future<HubWrite> put(String path, Object? value, {int? ifRev}) async {
    _check();
    final current = docs[path];
    if (ifRev != null && (current?.rev ?? 0) != ifRev) return HubConflict(current);
    docs[path] = HubDoc(path: path, rev: ++rev, value: value);
    return HubWritten(rev);
  }

  @override
  Future<HubWrite> delete(String path, {int? ifRev}) async {
    _check();
    final current = docs[path];
    if (ifRev != null && (current?.rev ?? 0) != ifRev) return HubConflict(current);
    docs.remove(path);
    return HubWritten(++rev);
  }

  @override
  Future<HubChanges> changes(int since, {Duration wait = Duration.zero}) async {
    _check();
    final changed = [
      for (final doc in docs.values)
        if (doc.rev > since) HubChange(path: doc.path, rev: doc.rev),
    ]..sort((a, b) => a.rev.compareTo(b.rev));
    // Like the real hub's long poll: wait a little when there is no news.
    if (changed.isEmpty) await Future<void>.delayed(const Duration(milliseconds: 10));
    return HubChanges(rev: rev, changes: changed);
  }

  @override
  void close() {}
}

void main() {
  setUp(resetSharedPreferencesForTest);

  late FakeHub fake;
  late ChannelHub hub;

  Future<VirtualChannelStore> connected() async {
    fake = FakeHub();
    hub = ChannelHub(
      connect: (_) => fake,
      changeWait: Duration.zero,
      retryEvery: const Duration(milliseconds: 20),
    );
    addTearDown(hub.dispose);
    final store = VirtualChannelStore(hub: hub);
    return store;
  }

  test('the first TV to find the hub shares its channels and their schedules', () async {
    final store = await connected();
    await store.upsert('p1', channel('a', 101));
    await store.savePlayout('p1', 'a', PlayoutState(cursor: DateTime.utc(2026, 12, 15)));

    await hub.find(['192.168.1.5']);
    expect(hub.status, HubStatus.connected);

    expect((await store.load('p1')).map((c) => c.id), ['a']);
    expect(fake.docs['channels']!.value, isA<List<Object?>>());
    expect(fake.docs['playout/a'], isNotNull);

    // Every profile sees the shared channels.
    expect((await store.load('p2')).map((c) => c.id), ['a']);
  });

  test('edits made by two TVs at once both land', () async {
    final store = await connected();
    await hub.find(['192.168.1.5']);
    await store.upsert('p1', channel('a', 101));

    // Another TV adds a channel; this one has not heard yet.
    final theirs = fake.docs['channels']!;
    await fake.put('channels', [...(theirs.value! as List), channel('b', 102).toJson()], ifRev: theirs.rev);

    final channels = await store.upsert('p1', channel('c', 103));
    expect(channels.map((c) => c.id), ['a', 'b', 'c']);
  });

  test("a schedule saved over another TV's newer one is refused", () async {
    final store = await connected();
    await hub.find(['192.168.1.5']);
    final mine = await store.loadPlayoutEntry('p1', 'a');
    expect(mine.rev, 0);

    await fake.put('playout/a', PlayoutState(cursor: DateTime.utc(2026, 12, 15)).toJson());
    final later = PlayoutState(cursor: DateTime.utc(2026, 12, 16));
    expect(await store.savePlayoutIf('p1', 'a', later, rev: mine.rev), isFalse);
  });

  test('when the hub stops answering, the last copy is used and edits wait for it', () async {
    final store = await connected();
    await hub.find(['192.168.1.5']);
    await store.upsert('p1', channel('a', 101));

    fake.down = true;
    expect((await store.load('p1')).map((c) => c.id), ['a']);
    expect(hub.status, HubStatus.unreachable);
    await store.upsert('p1', channel('b', 102));

    fake.down = false;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(hub.status, HubStatus.connected);
    expect((await store.load('p1')).map((c) => c.id), ['a', 'b']);
    expect((fake.docs['channels']!.value! as List).length, 2);
  });

  test('hub hosts come from local server addresses', () {
    expect(
      hubHostsFrom([
        'https://192-168-1-20.0123abcd.plex.direct:32400',
        'http://192.168.1.20:32400',
        'https://plex.example.com',
        'http://nas.local:8096',
      ]),
      ['192.168.1.20', 'nas.local'],
    );
    expect(HubAddress('192.168.1.20').uri.toString(), 'http://192.168.1.20:32700');
    expect(HubAddress('http://hub.lan:8000').uri.toString(), 'http://hub.lan:8000');
  });
}
