import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/break_service.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/commercial_breaks.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_service.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';
import 'package:plezy/virtual_channels/virtual_channels_provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

const min = Duration(minutes: 1);

ScheduleEntry entry(String key, Duration length) => ScheduleEntry(key: key, duration: length);

/// 10:00 UTC, on the grid.
final t0 = DateTime.utc(2026, 12, 19, 10);

ChannelPlayout playout({
  required List<ScheduleEntry> lineup,
  List<ScheduleEntry> clips = const [],
  Map<String, List<Duration>> marks = const {},
  ProgramStarts starts = ProgramStarts.halfHour,
  bool commercials = true,
  Map<String, int> skipped = const {},
}) => ChannelPlayout(
  channelId: 'c',
  lineup: Lineup(lineup, order: PoolOrder.inOrder),
  filler: Lineup(clips),
  utc: true,
  programStarts: starts,
  commercialBreaks: commercials,
  breakMarks: marks,
  skippedAirings: skipped,
);

List<ScheduledProgram> programs(ChannelPlayout p, {Duration span = const Duration(minutes: 59), PlayoutState? from}) =>
    [for (final (program, _) in p.generate(from ?? PlayoutState(cursor: t0), t0.add(span))) program];

/// When each program first starts.
Map<String, DateTime> firstStarts(List<ScheduledProgram> aired) => {
  for (final p in aired.reversed)
    if (!p.isFiller) p.entry.key: p.start,
};

void main() {
  group('episodes cut at their marks', () {
    final episode = entry('e1', min * 22);
    final next = entry('e2', min * 22);
    final clips = [entry('c60', const Duration(seconds: 60)), entry('c120', const Duration(seconds: 120))];
    final marks = {
      'e1': [min * 7, min * 15],
    };

    test('one whole clip at each mark, the rest of the spare time at the end, next program on the mark', () {
      final aired = programs(playout(lineup: [episode, next], clips: clips, marks: marks));
      final parts = aired.where((p) => p.entry.key == 'e1').toList();
      expect([for (final p in parts) p.entryOffset], [Duration.zero, min * 7, min * 15]);
      expect([for (final p in parts) p.continues], [true, true, false]);
      expect(parts.fold(Duration.zero, (sum, p) => sum + p.end.difference(p.start)), min * 22);
      // Each part ends where a single clip starts, and the clip ends where the
      // next part starts.
      for (var i = 0; i < 2; i++) {
        final clip = aired[aired.indexOf(parts[i]) + 1];
        expect(clip.isFiller, isTrue);
        expect(clip.start, parts[i].end);
        expect(clip.end, parts[i + 1].start);
      }
      expect(parts.last.end.isAfter(t0.add(min * 22)), isTrue);
      expect(parts.last.end.isAfter(t0.add(min * 30)), isFalse);
      expect(aired.firstWhere((p) => p.entry.key == 'e2').start, t0.add(min * 30));
    });

    test('the part on air tunes in at its place in the episode', () {
      final run = playout(
        lineup: [episode, next],
        clips: clips,
        marks: marks,
      ).run(PlayoutState(cursor: t0), t0.add(min * 10));
      final now = t0.add(min * 10);
      final onAir = run.programAt(now)!;
      expect(onAir.entry.key, 'e1');
      expect(onAir.entryOffset, min * 7);
      expect(onAir.offsetAt(now), min * 7 + now.difference(onAir.start));
      expect(onAir.itemEnd, min * 15);
    });

    test('a saved state mid-break carries on exactly the same', () {
      final p = playout(lineup: [episode, next], clips: clips, marks: marks);
      final steps = p.generate(PlayoutState(cursor: t0), t0.add(const Duration(hours: 1)));
      final (clip, before) = steps.firstWhere((s) => s.$1.isFiller);
      final restored = PlayoutState.fromJson(jsonDecode(jsonEncode(before.toJson())))!;
      expect(restored.part?.key, 'e1');
      expect(restored.clipBy, isNotNull);
      final again = [for (final (program, _) in p.generate(restored, t0.add(const Duration(hours: 1)))) program];
      final expected = [for (final (program, _) in steps) program].skipWhile((p) => p != clip).toList();
      expect(
        [for (final p in again) '${p.entry.key}@${p.start}'],
        [for (final p in expected) '${p.entry.key}@${p.start}'],
      );
    });

    test('a later run from the committed state agrees with the first', () {
      final p = playout(lineup: [episode, next, entry('e3', min * 22)], clips: clips, marks: marks);
      final first = p.run(null, t0);
      final later = p.run(first.committed, t0.add(min * 12));
      final at = t0.add(min * 20);
      expect(later.programAt(at)?.airingKey, first.programAt(at)?.airingKey);
    });

    test('without a clip that fits the spare time, the episode plays whole', () {
      final aired = programs(playout(lineup: [episode, next], clips: [entry('long', min * 9)], marks: marks));
      expect(aired.first.entry.key, 'e1');
      expect(aired.first.continues, isFalse);
      expect(aired.first.end, t0.add(min * 22));
      expect(aired.firstWhere((p) => p.entry.key == 'e2').start, t0.add(min * 30));
    });

    test('countdown only: never cut, as a cut would be dead air', () {
      final aired = programs(playout(lineup: [episode, next], marks: marks));
      expect(aired.where((p) => p.continues), isEmpty);
    });

    test('an episode without marks keeps its break at the end', () {
      final aired = programs(playout(lineup: [next, episode], clips: clips, marks: const {}));
      expect(aired.first.entry.key, 'e2');
      expect(aired.first.end, t0.add(min * 22));
      expect(aired.where((p) => p.continues), isEmpty);
    });

    test('commercial breaks off: marks are ignored', () {
      final aired = programs(playout(lineup: [episode, next], clips: clips, marks: marks, commercials: false));
      expect(aired.where((p) => p.continues), isEmpty);
    });

    test('a long episode on the hourly grid keeps its breaks inside the hour', () {
      final hour = entry('long', min * 44);
      final aired = programs(
        playout(
          lineup: [hour, next],
          clips: clips,
          starts: ProgramStarts.hourly,
          marks: {
            'long': [min * 12, min * 30],
          },
        ),
        span: const Duration(hours: 2),
      );
      final parts = aired.where((p) => p.entry.key == 'long').toList();
      expect(parts, hasLength(3));
      expect(parts.last.end.isAfter(t0.add(min * 60)), isFalse);
      expect(aired.firstWhere((p) => p.entry.key == 'e2').start, t0.add(min * 60));
    });

    test('skipping a part skips the rest of the episode', () {
      final p = playout(lineup: [episode, next], clips: clips, marks: marks);
      final firstPart = programs(p).first;
      final skipped = playout(
        lineup: [episode, next],
        clips: clips,
        marks: marks,
        skipped: {firstPart.airingKey: t0.add(min * 2).millisecondsSinceEpoch},
      );
      final aired = programs(skipped);
      expect(aired.where((p) => p.entry.key == 'e1' && p.entryOffset > Duration.zero), isEmpty);
      expect(aired.firstWhere((p) => p.entry.key == 'e2').start, t0.add(min * 30));
    });
  });

  group('short programs share a half hour', () {
    final shorts = [entry('s1', min * 11), entry('s2', min * 11), entry('s3', min * 11)];
    final clip = [entry('c60', const Duration(seconds: 60))];

    test('two short programs with one clip between them, the next on the mark', () {
      final aired = programs(playout(lineup: shorts, clips: clip));
      final starts = firstStarts(aired);
      expect(starts['s1'], t0);
      expect(aired[1].isFiller, isTrue);
      expect(aired[1].start, t0.add(min * 11));
      expect(starts['s2'], t0.add(min * 12));
      expect(starts['s3'], t0.add(min * 30));
    });

    test('without clips they run back to back inside the half hour', () {
      final aired = programs(playout(lineup: shorts));
      expect(aired[1].entry.key, 's2');
      expect(aired[1].start, t0.add(min * 11));
      expect(aired[2].start, t0.add(min * 30));
    });

    test('on the hourly grid a group still fills a half hour, then breaks to the hour', () {
      final aired = programs(
        playout(lineup: shorts, clips: clip, starts: ProgramStarts.hourly),
        span: const Duration(hours: 2),
      );
      final starts = firstStarts(aired);
      expect(starts['s2'], t0.add(min * 12));
      expect(starts['s3'], t0.add(min * 60));
    });

    test('commercial breaks off: one short program per slot, as before', () {
      final aired = programs(playout(lineup: shorts, clips: clip, commercials: false));
      final starts = firstStarts(aired);
      expect(starts['s2'], t0.add(min * 30));
    });
  });

  group('channel wiring', () {
    setUp(resetSharedPreferencesForTest);

    late DateTime now;
    late List<String> requests;

    MediaItem episode(String id, int ms) =>
        testMediaItem(id: id, title: id, kind: MediaKind.episode, durationMs: ms, serverId: 'srv');

    final service = BreakService(
      client: MockClient((request) async {
        requests.add(request.url.path);
        return switch (request.url.path) {
          '/breaks.json' => http.Response(
            jsonEncode({
              'episodes': {
                'e1': {
                  'durationMs': 1320400,
                  'breaksMs': [420000, 900000],
                },
                'e2': {
                  'durationMs': 1400000,
                  'breaksMs': [420000],
                },
              },
            }),
            200,
          ),
          '/catalog.json' => http.Response(
            jsonEncode({
              'clips': [
                {'id': 'a1', 'title': 'Soda', 'durationMs': 60000, 'size': 1},
                {'id': 'b2', 'title': 'Cereal', 'durationMs': 90000, 'size': 1},
              ],
            }),
            200,
          ),
          _ => http.Response('', 204),
        };
      }),
    );

    VirtualChannel channel({bool commercials = true, BreakClipSource? clips = const ArchiveBreakClips()}) =>
        VirtualChannel(
          id: 'toons',
          number: 7,
          name: 'Toons',
          lineup: const ContentPool(
            order: PoolOrder.inOrder,
            sources: [ShowSource(serverId: 'srv', showId: '1', title: 'Show')],
          ),
          programStarts: ProgramStarts.halfHour,
          breakClips: clips,
          commercialBreaks: commercials,
          breakService: 'http://media.local:3142/breaks.json',
        );

    final resolver = _Resolver([episode('e1', 1320000), episode('e2', 1320000), episode('e3', 1320000)]);

    VirtualChannelService channels() => VirtualChannelService(
      resolver: resolver,
      store: VirtualChannelStore(),
      utc: true,
      now: () => now,
      breaks: service,
    );

    setUp(() {
      now = t0;
      requests = [];
    });

    test('cuts only episodes whose running time matches, with Archive clips in the breaks', () async {
      final run = await channels().run('p', channel());
      final cut = run.run.programs.where((p) => p.continues).map((p) => p.entry.key).toSet();
      expect(cut, {'srv:e1'}, reason: 'e2 is another file (its running time differs)');
      final clip = run.run.programs.firstWhere((p) => p.isFiller);
      expect(archiveStreamUrl(run.itemFor(clip)!), startsWith('http://media.local:3142/clips/'));
    });

    test('the guide shows an episode in parts as one program', () async {
      final run = await channels().run('p', channel());
      final guide = run.guide(t0, t0.add(const Duration(hours: 1)));
      expect([for (final g in guide) g.$2.id], ['e1', 'e2']);
      expect(guide.first.$1.start, t0);
      expect(guide.first.$1.end.isAfter(t0.add(min * 22)), isTrue, reason: 'it ends after its breaks');
      expect(guide[1].$1.start, t0.add(min * 30));
    });

    test('a channel without commercial breaks or Archive clips never asks the break service', () async {
      await channels().run('p', channel(commercials: false, clips: null));
      expect(requests, isEmpty);
    });

    test('the player cuts to the break, the break leads back into the episode, and clips are cached ahead', () async {
      final store = VirtualChannelStore();
      final provider = VirtualChannelsProvider(
        clients: () => const {},
        store: store,
        service: VirtualChannelService(resolver: resolver, store: store, utc: true, now: () => now, breaks: service),
        now: () => now,
      );
      await provider.setActiveProfileId('p');
      await provider.save(channel());

      final first = (await provider.tune(provider.channels.single))!;
      expect(first.item.id, 'e1');
      expect(first.offset, Duration.zero);
      expect(first.controller.cutAt, min * 7);
      await Future<void>.delayed(Duration.zero);
      expect(requests.where((r) => r.startsWith('/prefetch/')), isNotEmpty);

      // At the cut: the break's clip, with the episode up next.
      now = t0.add(min * 7);
      final clip = (await first.controller.afterProgram(first.item))!;
      expect(isArchiveClip(clip.item), isTrue);
      expect(clip.controller.upNext?.next?.id, 'e1');
      expect(clip.controller.cutAt, isNull);

      // A clip that won't play: straight back into the episode, at the mark.
      final back = (await clip.controller.skipBreak())!;
      expect(back.item.id, 'e1');
      expect(back.offset, min * 7);
      expect(back.controller.cutAt, min * 15);
    });
  });
}

class _Resolver extends LineupResolver {
  _Resolver(this.items) : super(clients: () => const {});

  final List<MediaItem> items;

  @override
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async => items;
}
