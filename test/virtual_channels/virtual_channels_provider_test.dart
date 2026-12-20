import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_service.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';
import 'package:plezy/virtual_channels/virtual_channels_provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

MediaItem episode(String id, int minutes) =>
    testMediaItem(id: id, title: id, kind: MediaKind.episode, durationMs: minutes * 60000, serverId: 'srv');

/// Serves each show source's episodes by show id.
class ShowsResolver extends LineupResolver {
  ShowsResolver(this.shows) : super(clients: () => const {});

  final Map<String, List<MediaItem>> shows;

  @override
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async => [
    for (final source in pool.sources)
      if (source is ShowSource) ...?shows[source.showId],
  ];
}

ContentPool show(String showId) => ContentPool(
  order: PoolOrder.inOrder,
  sources: [ShowSource(serverId: 'srv', showId: showId, title: showId)],
);

VirtualChannel channel(String id, int number, {ContentPool? lineup, List<ChannelBlock> blocks = const []}) =>
    VirtualChannel(id: id, number: number, name: id, lineup: lineup ?? show(id), blocks: blocks);

void main() {
  setUp(resetSharedPreferencesForTest);

  late DateTime now;

  VirtualChannelsProvider provider(Map<String, List<MediaItem>> shows) {
    final store = VirtualChannelStore();
    return VirtualChannelsProvider(
      clients: () => const {},
      store: store,
      service: VirtualChannelService(resolver: ShowsResolver(shows), store: store, utc: true, now: () => now),
      now: () => now,
    );
  }

  setUp(() => now = DateTime.utc(2026, 12, 18, 20));

  test('startup waits for the profile and opens the guide only once', () async {
    final store = VirtualChannelStore();
    await store.saveStartup(ChannelStartup.guide);
    await store.upsert('p1', channel('a', 101));
    final p = provider(const {});
    final startup = p.takeStartup();
    await p.setActiveProfileId('p1');
    expect((await startup)?.guide, isTrue);
    expect(await p.takeStartup(), isNull);
  });

  test('only opened channels resume, scoped to the profile and still present', () async {
    final p = provider({'a': [episode('A0', 30)]});
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    await p.save(channel('b', 102));
    await p.setStartup(ChannelStartup.lastChannel);
    final target = (await p.tune(p.channels.first))!;
    final store = VirtualChannelStore();
    expect(await store.loadLastChannel('p1'), isNull);
    target.controller.watching(target.item);
    await Future<void>.delayed(Duration.zero);
    expect(await store.loadLastChannel('p1'), 'a');
    expect(await store.loadLastChannel('p2'), isNull);
    final next = provider(const {});
    await next.setActiveProfileId('p1');
    expect((await next.takeStartup())?.channel?.id, 'a');
    await next.remove('a');
    final afterRemoval = provider(const {});
    await afterRemoval.setActiveProfileId('p1');
    expect(await afterRemoval.takeStartup(), isNull);
  });

  test('loads the active profile\'s channels and saves changes', () async {
    final p = provider(const {});
    await p.setActiveProfileId('p1');
    await p.save(channel('b', 102));
    await p.save(channel('a', 101));
    expect(p.channels.map((c) => c.id), ['a', 'b']);

    await p.setActiveProfileId('p2');
    expect(p.channels, isEmpty);
    await p.setActiveProfileId('p1');
    expect(p.channels.map((c) => c.id), ['a', 'b']);

    await p.remove('a');
    expect(p.channels.map((c) => c.id), ['b']);
  });

  test('tune opens the program on air at the right position', () async {
    final p = provider({
      'a': [episode('A0', 30), episode('A1', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));

    now = now.add(const Duration(minutes: 40));
    // First run anchors the schedule at the time of the first tune.
    final first = await p.tune(p.channels.single);
    expect(first!.item.id, 'A0');
    expect(first.offset, Duration.zero);

    now = now.add(const Duration(minutes: 40));
    final later = await p.tune(p.channels.single);
    expect(later!.item.id, 'A1');
    expect(later.offset, const Duration(minutes: 10));
    expect(later.controller.channelNumber, 101);
  });

  test('after a program, the program on air plays from where it is', () async {
    final p = provider({
      'a': [episode('A0', 30), episode('A1', 30), episode('A2', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    final first = await p.tune(p.channels.single);

    // The viewer paused for five minutes, so A0 ends five minutes late.
    now = now.add(const Duration(minutes: 35));
    final next = await first!.controller.afterProgram(first.item);
    expect(next!.item.id, 'A1');
    expect(next.offset, const Duration(minutes: 5));
  });

  test('a program that ended early hands over to the next one from the top', () async {
    final p = provider({
      'a': [episode('A0', 30), episode('A1', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    final first = await p.tune(p.channels.single);

    // The viewer skipped ahead and finished A0 after ten minutes.
    now = now.add(const Duration(minutes: 10));
    final next = await first!.controller.afterProgram(first.item);
    expect(next!.item.id, 'A1');
    expect(next.offset, Duration.zero);
  });

  test('changing channel wraps around and skips channels with nothing on', () async {
    final p = provider({
      'a': [episode('A0', 30)],
      'c': [episode('C0', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    await p.save(channel('b', 102)); // nothing to play
    await p.save(channel('c', 103));
    final onA = await p.tune(p.channels.first);

    final up = await onA!.controller.adjacent(1);
    expect(up!.item.id, 'C0');
    final down = await onA.controller.adjacent(-1);
    expect(down!.item.id, 'C0');
    final backUp = await up.controller.adjacent(1);
    expect(backUp!.item.id, 'A0');
  });

  test('an off-air channel plays a program starting within 30 minutes, not later', () async {
    final cartoons = TimeSlotBlock(
      id: 'cartoons',
      title: 'Cartoons',
      recurrence: Recurrence.once(date: DateTime(2026, 12, 18), startMinute: 20 * 60 + 20),
      pool: show('slot'),
      lengthMinutes: 60,
    );
    final p = provider({
      'slot': [episode('S0', 22)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('empty', 101, lineup: const ContentPool(), blocks: [cartoons]));

    final soon = await p.tune(p.channels.single);
    expect(soon!.item.id, 'S0');
    expect(soon.offset, Duration.zero);
    // The player waits for it instead of starting early.
    expect(soon.controller.startsAt, isNotNull);
    expect(soon.controller.startsAt!.isAfter(now), isTrue);

    now = DateTime.utc(2026, 12, 18, 19);
    await p.setActiveProfileId('p2');
    await p.save(channel('empty', 101, lineup: const ContentPool(), blocks: [cartoons]));
    expect(await p.tune(p.channels.single), isNull);
  });

  test('several presses at once move that many channels, skipping known empty ones', () async {
    final p = provider({
      'a': [episode('A0', 30)],
      'c': [episode('C0', 30)],
      'd': [episode('D0', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    await p.save(channel('b', 102)); // nothing to play
    await p.save(channel('c', 103));
    await p.save(channel('d', 104));
    final onA = await p.tune(p.channels.first);

    // Nothing is known about the others yet: the banner counts every channel.
    expect(onA!.controller.peek(1)?.number, 102);
    expect(onA.controller.peek(1)?.onAir, isNull);

    // Two presses count channel b, not yet known to be empty: c.
    final twoUp = await onA.controller.adjacent(2);
    expect(twoUp!.item.id, 'C0');
    // One press tries b, finds nothing on, and goes on to c.
    final oneUp = await onA.controller.adjacent(1);
    expect(oneUp!.item.id, 'C0');
    // Channel b is now known to be empty, so two steps from a reach d.
    expect(onA.controller.peek(2)?.number, 104);
    expect((await onA.controller.adjacent(2))!.item.id, 'D0');
    // More presses than channels stop on the last one.
    expect((await onA.controller.adjacent(9))!.item.id, 'D0');
  });

  test('preparing the neighbours lets the banner show what they air', () async {
    final p = provider({
      'a': [episode('A0', 30)],
      'b': [episode('B0', 30)],
      'c': [episode('C0', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    await p.save(channel('b', 102));
    await p.save(channel('c', 103));
    final onB = await p.tune(p.channels[1]);

    await p.prepareNeighbors(p.channels[1]);
    final up = onB!.controller.peek(1);
    expect(up?.number, 103);
    expect(up?.onAir?.id, 'C0');
    expect(onB.controller.peek(-1)?.onAir?.id, 'A0');
  });

  test('a schedule worked out ahead is reused, and dropped when a channel changes', () async {
    final p = provider({
      'a': [episode('A0', 30), episode('A1', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    final first = await p.tune(p.channels.single);
    // On air now: nothing to wait for.
    expect(first!.controller.startsAt, isNull);
    now = now.add(const Duration(minutes: 5));
    final again = await p.tune(p.channels.single);
    expect(again!.item.id, first.item.id);
    expect(again.offset, const Duration(minutes: 5));

    await p.save(channel('a', 101, lineup: show('a')));
    expect((await p.tune(p.channels.single))!.offset, const Duration(minutes: 5));
  });

  test('quick start plays files as they are and is remembered on the device', () async {
    final p = provider({
      'a': [episode('A0', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    expect(p.quickStart, isFalse);
    expect((await p.tune(p.channels.single))!.playOriginal, isFalse);

    await p.setQuickStart(true);
    final target = await p.tune(p.channels.single);
    expect(target!.playOriginal, isTrue);
    // No server away from home here, so no version is forced.
    expect(target.mediaIndex, isNull);

    final other = provider(const {});
    await other.setActiveProfileId('p2');
    expect(other.quickStart, isTrue);
  });

  test('keep display mode reaches the player and is remembered on the device', () async {
    final p = provider({
      'a': [episode('A0', 30)],
    });
    await p.setActiveProfileId('p1');
    await p.save(channel('a', 101));
    expect(p.keepDisplayMode, isFalse);
    expect((await p.tune(p.channels.single))!.controller.keepDisplayMode, isFalse);

    await p.setKeepDisplayMode(true);
    expect((await p.tune(p.channels.single))!.controller.keepDisplayMode, isTrue);

    final other = provider(const {});
    await other.setActiveProfileId('p2');
    expect(other.keepDisplayMode, isTrue);
  });
}
