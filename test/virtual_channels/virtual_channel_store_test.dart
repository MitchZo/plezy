import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/prefs.dart';

VirtualChannel channel(String id, int number) => VirtualChannel(
  id: id,
  number: number,
  name: 'Channel $number',
  lineup: const ContentPool(sources: [MovieRuleSource(MovieRule(genres: ['Action']))]),
);

void main() {
  setUp(resetSharedPreferencesForTest);

  test('startup defaults to picker and preserves the previous guide toggle until changed', () async {
    final store = VirtualChannelStore();
    expect(await store.loadStartup(), ChannelStartup.picker);
    await (await SharedPreferences.getInstance()).setBool('virtual_channels.v1.open_to_guide', true);
    expect(await store.loadStartup(), ChannelStartup.guide);
    await store.saveStartup(ChannelStartup.picker);
    expect(await store.loadStartup(), ChannelStartup.picker);
  });

  test('channels are kept per profile and sorted by number', () async {
    final store = VirtualChannelStore();
    await store.upsert('p1', channel('b', 102));
    await store.upsert('p1', channel('a', 101));
    await store.upsert('p2', channel('c', 101));

    expect((await store.load('p1')).map((c) => c.id), ['a', 'b']);
    expect((await store.load('p2')).map((c) => c.id), ['c']);
  });

  test('upsert replaces a channel with the same id', () async {
    final store = VirtualChannelStore();
    await store.upsert('p1', channel('a', 101));
    await store.upsert('p1', channel('a', 101).copyWith(name: 'Renamed'));

    final channels = await store.load('p1');
    expect(channels, hasLength(1));
    expect(channels.single.name, 'Renamed');
  });

  test('remove deletes the channel and its playout state', () async {
    final store = VirtualChannelStore();
    await store.upsert('p1', channel('a', 101));
    await store.upsert('p1', channel('b', 102));
    await store.savePlayout('p1', 'a', PlayoutState(cursor: DateTime.utc(2026)));
    await store.remove('p1', 'a');

    expect((await store.load('p1')).map((c) => c.id), ['b']);
    expect(await store.loadPlayout('p1', 'a'), isNull);
  });

  test('playout state round-trips', () async {
    final store = VirtualChannelStore();
    final state = PlayoutState(
      cursor: DateTime.utc(2026, 12, 19, 6),
      rotations: {'lineup': RotationState(cycle: 2, lastKey: 'x', remaining: ['y'], aired: {'x'})},
    );
    await store.savePlayout('p1', 'a', state);
    expect((await store.loadPlayout('p1', 'a'))!.toJson(), state.toJson());
  });

  test('unreadable stored data loads as empty', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('virtual_channels.v1.p1', '{not json');
    await prefs.setString('virtual_channels.v1.playout.p1.a', '[]');
    expect(await VirtualChannelStore().load('p1'), isEmpty);
    expect(await VirtualChannelStore().loadPlayout('p1', 'a'), isNull);
  });

  test('nextFreeChannelNumber counts up from the highest channel', () {
    expect(nextFreeChannelNumber(const []), 101);
    expect(nextFreeChannelNumber([channel('a', 101), channel('b', 103)]), 104);
    expect(nextFreeChannelNumber([channel('a', 7)]), 8);
    expect(nextFreeChannelNumber([channel('a', 250), channel('b', 102)]), 251);
  });
}
