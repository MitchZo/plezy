import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_service.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

MediaItem episode(String id, int minutes) =>
    testMediaItem(id: id, title: id, kind: MediaKind.episode, durationMs: minutes * 60000, serverId: 'srv');

MediaItem movie(String id, int minutes, {String? date}) =>
    testMediaItem(id: id, title: id, originallyAvailableAt: date, durationMs: minutes * 60000, serverId: 'srv');

class FakeResolver extends LineupResolver {
  FakeResolver() : super(clients: () => const {});

  List<MediaItem> lineupItems = [];
  List<MediaItem> collectionItems = [];
  int poolCalls = 0;
  int showCalls = 0;

  @override
  Future<List<MediaItem>> allEpisodesOf(List<ShowSource> shows) async => collectionItems;

  @override
  Future<List<MediaItem>> allShows() async {
    showCalls++;
    return [
      testMediaItem(id: '1', serverId: 'srv', title: 'Drama', kind: MediaKind.show, contentRating: 'TV-MA'),
      testMediaItem(id: '1', serverId: 'other', title: 'Kids', kind: MediaKind.show, contentRating: 'TV-G'),
    ];
  }

  @override
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async {
    poolCalls++;
    return lineupItems;
  }

  @override
  Future<List<MediaItem>> resolveCollection(CollectionSource source) async => collectionItems;
}

VirtualChannel showChannel({PoolOrder order = PoolOrder.shuffle, List<ChannelBlock> blocks = const []}) =>
    VirtualChannel(
      id: 'cartoons',
      number: 101,
      name: 'Cartoons',
      lineup: ContentPool(
        order: order,
        sources: const [ShowSource(serverId: 'srv', showId: '1', title: 'Show')],
      ),
      blocks: blocks,
    );

void main() {
  setUp(resetSharedPreferencesForTest);

  const christmas = SeasonEntry(
    id: 'xmas',
    name: 'Christmas',
    fromMonth: 12,
    fromDay: 1,
    toMonth: 12,
    toDay: 31,
    holiday: true,
    words: ['Christmas'],
  );

  test('season rating exclusions survive editing and old entries default to unrestricted', () {
    expect(SeasonEntry.fromJson(christmas.toJson())!.excludedContentRatings, isEmpty);
    final entry = christmas.copyWith(excludedContentRatings: ['R', 'TV-MA']).copyWith(name: 'Family');
    expect(SeasonEntry.fromJson(entry.toJson())!.excludedContentRatings, ['R', 'TV-MA']);
  });

  test('holiday ratings filter automatic and listed matches and fall back to the same server’s show', () async {
    final resolver = FakeResolver()
      ..collectionItems = [
        episode('Christmas drama', 60).copyWith(grandparentId: '1'),
        episode('Christmas cartoon', 30).copyWith(grandparentId: '1', contentRating: 'TV-G'),
        episode('Christmas special', 30).copyWith(contentRating: ' us/tv-ma '),
        episode('Christmas unknown', 30),
      ]
      ..lineupItems = [movie('listed', 90).copyWith(contentRating: 'R')];
    final service = VirtualChannelService(resolver: resolver, store: VirtualChannelStore());
    final entry = christmas.copyWith(sources: showChannel().lineup.sources);
    Future<List<String>> picks(List<String> ratings) async {
      final plan = SeasonalPlan(movies: false, entries: [entry.copyWith(excludedContentRatings: ratings)]);
      return (await service.seasonalItems(plan))['xmas']!.map((item) => item.id).toList();
    }

    expect(await picks([]), hasLength(5));
    expect(resolver.showCalls, 0);
    expect(await picks(['TV-MA', 'R']), ['Christmas cartoon', 'Christmas unknown']);
    expect(await picks(['TV-MA', 'R', 'NR']), ['Christmas cartoon']);
    expect(await picks([]), hasLength(5));
    expect(resolver.showCalls, 1);
  });

  test('tune returns the episode on air and where to start it', () async {
    var now = DateTime.utc(2026, 12, 18, 20);
    final resolver = FakeResolver()..lineupItems = [for (var i = 0; i < 4; i++) episode('E$i', 30)];
    final service = VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(),
      utc: true,
      now: () => now,
    );

    final first = await service.tune('p1', showChannel(order: PoolOrder.inOrder));
    expect(first!.item.id, 'E0');
    expect(first.offset, Duration.zero);

    now = now.add(const Duration(minutes: 40));
    final later = await service.tune('p1', showChannel(order: PoolOrder.inOrder));
    expect(later!.item.id, 'E1');
    expect(later.offset, const Duration(minutes: 10));
  });

  test('saved state keeps episodes from repeating across runs', () async {
    var now = DateTime.utc(2026, 12, 18, 20);
    final resolver = FakeResolver()..lineupItems = [for (var i = 0; i < 6; i++) episode('E$i', 30)];
    final service = VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(),
      utc: true,
      now: () => now,
    );

    final seen = <String>[];
    for (var step = 0; step < 6; step++) {
      final result = await service.tune('p1', showChannel());
      seen.add(result!.item.id);
      now = now.add(const Duration(minutes: 30));
    }
    expect(seen.toSet(), hasLength(6));
  });

  test('lineups are cached until the TTL runs out', () async {
    var now = DateTime.utc(2026, 6);
    final resolver = FakeResolver()..lineupItems = [episode('E0', 30)];
    final service = VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(),
      lineupTtl: const Duration(hours: 6),
      now: () => now,
    );

    await service.run('p1', showChannel());
    await service.run('p1', showChannel());
    expect(resolver.poolCalls, 1);

    now = now.add(const Duration(hours: 7));
    await service.run('p1', showChannel());
    expect(resolver.poolCalls, 2);
  });

  test('a marathon plays its collection in release order, cut to the range', () async {
    final resolver = FakeResolver()
      ..lineupItems = [episode('E0', 30)]
      ..collectionItems = [
        movie('Return of the King', 201, date: '2003-12-17'),
        movie('Fellowship', 178, date: '2001-12-19'),
        movie('Two Towers', 179, date: '2002-12-18'),
      ];
    final service = VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(),
      utc: true,
      now: () => DateTime.utc(2026, 12, 19, 8),
    );
    final channel = showChannel(
      blocks: const [
        MarathonBlock(
          id: 'lotr',
          title: 'The Lord of the Rings',
          source: CollectionSource(serverId: 'srv', itemId: '42', title: 'LOTR'),
          recurrence: Recurrence.weekly(weekdays: [DateTime.saturday], startMinute: 720),
          toIndex: 2,
        ),
      ],
    );

    final channelRun = await service.run('p1', channel);
    final saturday = channelRun.guide(DateTime.utc(2026, 12, 19, 12), DateTime.utc(2026, 12, 19, 18));
    final marathon = [
      for (final (program, item) in saturday)
        if (program.source == ProgramSource.marathon) item.id,
    ];
    expect(marathon, ['Fellowship', 'Two Towers']);
  });
}
