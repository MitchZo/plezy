import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/hub/channel_hub.dart';
import 'package:plezy/virtual_channels/hub/hub_client.dart';
import 'package:plezy/virtual_channels/hub/rooms.dart';

import '../test_helpers/prefs.dart';
import 'channel_hub_test.dart' show FakeHub;

void main() {
  setUp(resetSharedPreferencesForTest);

  test('a TV sees what another has on, and can take it over', () async {
    final fake = FakeHub();
    final hub = ChannelHub(connect: (_) => fake, changeWait: Duration.zero);
    addTearDown(hub.dispose);
    await hub.find(['192.168.1.5']);

    final now = DateTime(2026, 12, 15, 20);
    final living = HouseholdRooms(hub, deviceId: 'living', deviceName: () async => 'Living Room', now: () => now);
    final kitchen = HouseholdRooms(hub, deviceId: 'kitchen', deviceName: () async => 'Kitchen', now: () => now);

    var stopped = false;
    await living.watching(
      channelId: 'c1',
      channelNumber: 105,
      channelName: 'Comedy',
      title: 'Seinfeld',
      until: now.add(const Duration(minutes: 20)),
      stop: () => stopped = true,
    );

    await kitchen.refresh();
    final rooms = kitchen.others();
    expect([for (final r in rooms) (r.name, r.channelNumber, r.title)], [('Living Room', 105, 'Seinfeld')]);

    await kitchen.askToStop(rooms.single);
    await living.onChange(HubChange(path: 'command/living', rev: fake.rev));
    expect(stopped, isTrue);
    expect(fake.docs['command/living'], isNull);

    await living.stopped();
    await kitchen.refresh();
    expect(kitchen.others(), isEmpty);
  });

  test('after a restart a TV still leaves itself out', () async {
    final fake = FakeHub();
    final hub = ChannelHub(connect: (_) => fake, changeWait: Duration.zero);
    addTearDown(hub.dispose);
    await hub.find(['192.168.1.5']);

    final now = DateTime(2026, 12, 15, 20);
    final before = HouseholdRooms(hub, deviceName: () async => 'Living Room', now: () => now);
    await before.watching(
      channelId: 'c1',
      channelNumber: 105,
      channelName: 'Comedy',
      title: 'Seinfeld',
      until: now.add(const Duration(minutes: 20)),
    );

    // The app is opened again: a new instance, the same saved id.
    final after = HouseholdRooms(hub, deviceName: () async => 'Living Room', now: () => now);
    await after.refresh();
    expect(after.others(), isEmpty);
  });
}
