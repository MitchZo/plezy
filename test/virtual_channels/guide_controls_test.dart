import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/guide_controls.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

void main() {
  const channel = VirtualChannel(id: 'one', number: 1, name: 'Christmas', lineup: ContentPool());
  final start = DateTime.utc(2026, 12, 25, 10);
  const half = Duration(minutes: 30);
  final lineup = Lineup([
    for (final key in ['a', 'b', 'c']) ScheduleEntry(key: key, duration: half),
  ], order: PoolOrder.inOrder);
  ChannelPlayout player(VirtualChannel ch) =>
      ChannelPlayout(channelId: ch.id, lineup: lineup, skippedAirings: ch.skippedAirings, utc: true);
  final original = player(channel).run(null, start);
  final first = original.programs.first;
  final second = original.programs[1];

  test('a future skip brings the next episode forward and allows later repeats', () {
    final updated = VirtualChannel.fromJson(channel.skipAiring(second, start).toJson());
    final run = player(updated).run(original.committed, start);
    expect(run.programs.take(4).map((p) => p.entry.key), ['a', 'c', 'a', 'b']);
    expect(run.programs[1].start, second.start);
    final retuned = player(updated).run(run.committed, second.start);
    expect(retuned.programs.first.entry.key, 'c');
    expect(player(channel).run(original.committed, start).programs[1].entry.key, 'b');
  });

  test('skipping now starts the replacement at zero and remains stable on retune', () {
    final now = start.add(const Duration(minutes: 12));
    final updated = channel.skipAiring(first, now);
    final run = player(updated).run(original.committed, now);
    expect(run.programs.first.entry.key, 'b');
    expect(run.programs.first.start, now);
    expect(player(updated).run(run.committed, now.add(const Duration(minutes: 1))).programs.first.start, now);
    expect(channel.skipAiring(first, first.end), same(channel));
  });

  test('a single-item channel waits for the next airing instead of immediately restarting', () {
    final updated = channel.skipAiring(first, start);
    final solo = ChannelPlayout(
      channelId: channel.id,
      lineup: Lineup([first.entry]),
      skippedAirings: updated.skippedAirings,
      utc: true,
    );
    final run = solo.run(null, start);
    expect(run.programAt(start), isNull);
    expect(run.programs.first.start, first.end);
  });

  test('an old skip does not remove a different title at the same time', () {
    final updated = channel.skipAiring(second, start);
    final changed = ChannelPlayout(
      channelId: channel.id,
      lineup: Lineup([lineup.entries.last]),
      skippedAirings: updated.skippedAirings,
      utc: true,
    );
    expect(changed.run(null, start).programs[1].entry.key, 'c');
  });

  test('episode, show and movie exclusions are independent and reversible across server copies', () {
    episode(int n, String server) => testMediaItem(
      id: 'e$n',
      serverId: server,
      kind: MediaKind.episode,
      title: 'Episode $n',
      grandparentTitle: 'Peaky Blinders',
      parentIndex: 1,
      index: n,
    );
    final movie = testMediaItem(id: 'm', title: 'Movie', year: 2001);
    final items = [episode(1, 'other'), episode(2, 'other'), movie];
    final hidden = channel.hideProgram(episode(1, 'home'));
    expect(hidden.visiblePrograms(items), items.skip(1));
    final all = VirtualChannel.fromJson(
      hidden.hideProgram(items[1], wholeShow: true).copyWith(name: 'Edited').toJson(),
    );
    expect(all.visiblePrograms(items), [movie]);
    expect(all.hideProgram(movie).visiblePrograms(items), isEmpty);
    expect(all.restoreProgram(all.hiddenPrograms.keys.last).visiblePrograms(items), items.skip(1));
    expect(channel.visiblePrograms(items), hasLength(3));
  });
}
