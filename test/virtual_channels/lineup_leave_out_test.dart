import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/seasons.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

void main() {
  final contest = testMediaItem(
    id: 'e1',
    serverId: 's1',
    kind: MediaKind.episode,
    title: 'The Contest',
    grandparentTitle: 'Seinfeld',
    parentIndex: 4,
    index: 11,
  );
  final sameOnAnotherServer = testMediaItem(
    id: 'x9',
    serverId: 's2',
    kind: MediaKind.episode,
    title: 'The Contest',
    grandparentTitle: 'Seinfeld',
    parentIndex: 4,
    index: 11,
  );
  final speed = testMediaItem(id: 'm1', serverId: 's1', title: 'Speed', year: 1994);

  test('an episode or movie is taken off on every server', () {
    final pool = ContentPool(leftOut: [leaveOutKey(contest), leaveOutKey(speed)]);
    expect(isTakenOff(pool, sameOnAnotherServer), isTrue);
    expect(isTakenOff(pool, testMediaItem(id: 'm2', serverId: 's2', title: 'Speed', year: 1994)), isTrue);
    expect(isTakenOff(pool, testMediaItem(id: 'm3', title: 'Speed 2', year: 1997)), isFalse);
  });

  test('a whole show is taken off', () {
    const pool = ContentPool(leftOutShows: ['seinfeld']);
    expect(isTakenOff(pool, contest), isTrue);
    expect(isTakenOff(pool, speed), isFalse);
  });

  test('what is taken off survives saving', () {
    final pool = ContentPool(leftOut: [leaveOutKey(speed)], leftOutShows: const ['seinfeld']);
    final again = ContentPool.fromJson(pool.toJson());
    expect(again.leftOut, pool.leftOut);
    expect(again.leftOutShows, ['seinfeld']);
    expect(const ContentPool().toJson().containsKey('leftOut'), isFalse);
  });
}
