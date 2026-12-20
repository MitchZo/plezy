import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/break_preview.dart';
import 'package:plezy/virtual_channels/channel_schedule.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel_service.dart';
import 'package:plezy/virtual_channels/virtual_channel_store.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

MediaItem episode(String id, int minutes) =>
    testMediaItem(id: id, title: id, kind: MediaKind.episode, durationMs: minutes * 60000, serverId: 'srv');

MediaItem clip(String id, int seconds) =>
    testMediaItem(id: id, title: id, kind: MediaKind.movie, durationMs: seconds * 1000, serverId: 'srv');

class FakeResolver extends LineupResolver {
  FakeResolver() : super(clients: () => const {});

  List<MediaItem> lineupItems = [];
  List<MediaItem> clips = [];
  int clipCalls = 0;

  @override
  Future<List<MediaItem>> resolvePool(ContentPool pool, {bool keepTakenOff = false}) async => lineupItems;

  @override
  Future<List<MediaItem>> resolveCollection(CollectionSource source) async {
    clipCalls++;
    return clips;
  }
}

const trailers = CollectionSource(serverId: 'srv', itemId: 'c1', title: 'Trailers');

VirtualChannel channel({ProgramStarts starts = ProgramStarts.halfHour, CollectionSource? filler = trailers}) =>
    VirtualChannel(
      id: 'toons',
      number: 7,
      name: 'Toons',
      lineup: const ContentPool(
        order: PoolOrder.inOrder,
        sources: [ShowSource(serverId: 'srv', showId: '1', title: 'Show')],
      ),
      programStarts: starts,
      breakClips: filler == null ? null : PlexBreakClips(filler),
    );

void main() {
  setUp(resetSharedPreferencesForTest);

  group('saved channels', () {
    test('a channel saved before breaks existed loads as back to back, and saves the same', () {
      final old = {
        'id': 'a',
        'number': 2,
        'name': 'A',
        'lineup': {'sources': <Object>[], 'order': 'shuffle'},
      };
      final loaded = VirtualChannel.fromJson(old);
      expect(loaded.programStarts, ProgramStarts.continuous);
      expect(loaded.breakClips, isNull);
      expect(loaded.commercialBreaks, isFalse);
      expect(loaded.toJson().containsKey('programStarts'), isFalse);
      expect(loaded.toJson().containsKey('breakFiller'), isFalse);
    });

    test('program starts and break clips round-trip', () {
      final loaded = VirtualChannel.fromJson(jsonDecode(jsonEncode(channel().toJson())) as Map<String, Object?>);
      expect(loaded.programStarts, ProgramStarts.halfHour);
      final clips = loaded.breakClips;
      expect(clips, isA<PlexBreakClips>());
      expect((clips! as PlexBreakClips).collection.itemId, 'c1');
      expect((clips as PlexBreakClips).collection.title, 'Trailers');
    });

    test('which Archive clips a channel airs round-trips, matching the channel by default', () {
      VirtualChannel reload(ArchiveBreakClips clips) => VirtualChannel.fromJson(
        jsonDecode(jsonEncode(channel(filler: null).copyWith(breakClips: clips).toJson())) as Map<String, Object?>,
      );
      final matched = reload(const ArchiveBreakClips()).breakClips as ArchiveBreakClips;
      expect(matched.match, ArchiveClipMatch.channel);
      final any = reload(const ArchiveBreakClips(match: ArchiveClipMatch.any)).breakClips as ArchiveBreakClips;
      expect(any.match, ArchiveClipMatch.any);
      final picked =
          reload(const ArchiveBreakClips(match: ArchiveClipMatch.categories, categories: ['kids', 'video-games']))
                  .breakClips
              as ArchiveBreakClips;
      expect(picked.match, ArchiveClipMatch.categories);
      expect(picked.categories, ['kids', 'video-games']);
    });

    test('Archive clips, commercial breaks and the break service round-trip', () {
      final saved = channel(filler: null).copyWith(
        breakClips: const ArchiveBreakClips(),
        commercialBreaks: true,
        breakService: ' http://media.local:3142/breaks.json ',
      );
      final json = saved.toJson();
      expect(json['breakClips'], 'archive');
      expect(json.containsKey('breakFiller'), isFalse);
      final loaded = VirtualChannel.fromJson(jsonDecode(jsonEncode(json)) as Map<String, Object?>);
      expect(loaded.breakClips, isA<ArchiveBreakClips>());
      expect(loaded.commercialBreaks, isTrue);
      expect(loaded.breakService, 'http://media.local:3142/breaks.json');
      expect(loaded.breakServiceBase.toString(), 'http://media.local:3142');
      expect(loaded.effectiveCommercialBreaks, isTrue);
    });

    test('commercial breaks need a grid and a valid break service', () {
      final on = channel().copyWith(commercialBreaks: true, breakService: 'http://media.local:3142');
      expect(on.effectiveCommercialBreaks, isTrue);
      expect(on.copyWith(programStarts: ProgramStarts.continuous).effectiveCommercialBreaks, isFalse);
      expect(channel().copyWith(commercialBreaks: true, breakService: 'ftp://x').effectiveCommercialBreaks, isFalse);
      expect(channel().copyWith(commercialBreaks: true).effectiveCommercialBreaks, isFalse);
    });

    test('an unknown program-starts value falls back to back to back', () {
      expect(ProgramStarts.fromId('every-ten-minutes'), ProgramStarts.continuous);
    });
  });

  group('service', () {
    final now = DateTime.utc(2026, 12, 18, 10);

    VirtualChannelService service(FakeResolver resolver) =>
        VirtualChannelService(resolver: resolver, store: VirtualChannelStore(), utc: true, now: () => now);

    test('a grid channel airs its clips in breaks, and the guide leaves them out', () async {
      final resolver = FakeResolver()
        ..lineupItems = [episode('e1', 22), episode('e2', 22)]
        ..clips = [clip('t1', 120), clip('t2', 150)];
      final run = await service(resolver).run('p', channel());
      final clipsOnAir = run.run.programs.where((p) => p.isFiller).toList();
      expect(clipsOnAir, isNotEmpty);
      expect(run.itemFor(clipsOnAir.first), isNotNull, reason: 'the player can open a clip');
      final guide = run.guide(now, now.add(const Duration(hours: 2)));
      expect(guide.map((g) => g.$1.isFiller), everyElement(isFalse));
      expect(guide.map((g) => g.$1.start).take(2), [now, now.add(const Duration(minutes: 30))]);
    });

    test('the guide without an end lists every program still to air', () async {
      final resolver = FakeResolver()
        ..lineupItems = [episode('e1', 22), episode('e2', 22)]
        ..clips = [clip('t1', 120)];
      final run = await service(resolver).run('p', channel());
      final later = now.add(const Duration(minutes: 40));
      final shows = run.run.programs.where((p) => !p.isFiller && p.end.isAfter(later));
      expect(run.guide(later).map((g) => g.$1.start), shows.map((p) => p.start));
    });

    test('a back-to-back channel ignores its clips and never loads them', () async {
      final resolver = FakeResolver()
        ..lineupItems = [episode('e1', 22), episode('e2', 22)]
        ..clips = [clip('t1', 120)];
      final run = await service(resolver).run('p', channel(starts: ProgramStarts.continuous));
      expect(run.run.programs.any((p) => p.isFiller), isFalse);
      expect(run.run.programs[1].start, now.add(const Duration(minutes: 22)));
      expect(resolver.clipCalls, 0);
    });

    for (final kind in [ChannelKind.movieFilters, ChannelKind.pickedMovies]) {
      test('a ${kind.id} channel saved with a grid and clips still runs movies back to back', () async {
        final resolver = FakeResolver()
          ..lineupItems = [clip('m1', 97 * 60), clip('m2', 121 * 60), clip('m3', 88 * 60)]
          ..clips = [clip('t1', 120)];
        final stale = VirtualChannel.fromJson({
          ...channel(starts: ProgramStarts.hourly).toJson(),
          'kind': kind.id,
          'lineup': {'sources': <Object>[], 'order': 'inOrder'},
        });
        expect(stale.programStarts, ProgramStarts.hourly, reason: 'the stale setting is kept as saved');
        expect(stale.effectiveProgramStarts, ProgramStarts.continuous);
        final run = await service(resolver).run('p', stale);
        final programs = run.run.programs;
        expect(programs.any((p) => p.isFiller), isFalse);
        for (var i = 1; i < programs.length; i++) {
          expect(programs[i].start, programs[i - 1].end, reason: 'no gap after ${programs[i - 1].entry.key}');
        }
        expect(resolver.clipCalls, 0);
      });
    }

    test('a legacy channel of only collections counts as movies and runs back to back', () {
      final legacy = VirtualChannel.fromJson({
        'id': 'old',
        'number': 3,
        'name': 'Old',
        'programStarts': 'halfHour',
        'lineup': {
          'sources': [
            {'type': 'collection', 'collection': trailers.toJson()},
          ],
        },
      });
      expect(legacy.kind, isNull);
      expect(legacy.effectiveKind, ChannelKind.pickedMovies);
      expect(legacy.effectiveProgramStarts, ProgramStarts.continuous);
    });

    test('show and seasonal channels keep their grid', () {
      for (final kind in [ChannelKind.oneShow, ChannelKind.shows, ChannelKind.seasonal]) {
        final c = VirtualChannel.fromJson({...channel().toJson(), 'kind': kind.id});
        expect(c.effectiveProgramStarts, ProgramStarts.halfHour, reason: kind.id);
      }
    });

    test('tuning in during the countdown part of a break finds nothing on air yet', () async {
      final resolver = FakeResolver()..lineupItems = [episode('e1', 22), episode('e2', 22)];
      final s = service(resolver);
      await s.run('p', channel(filler: null));
      final run = await s.run('p', channel(filler: null));
      expect(run.run.programAt(now.add(const Duration(minutes: 25))), isNull);
      expect(run.run.programAt(now.add(const Duration(minutes: 30)))?.entry.key, episode('e2', 22).globalKey);
    });
  });

  group('break preview', () {
    final now = DateTime.utc(2026, 12, 18, 10, 7, 12);

    test('lasts the shortest clip plus a countdown, or a longer countdown without clips', () {
      final clips = [
        ScheduleEntry(key: 'a', duration: const Duration(seconds: 90)),
        ScheduleEntry(key: 'b', duration: const Duration(seconds: 30)),
        ScheduleEntry(key: 'long', duration: const Duration(minutes: 20)),
      ];
      expect(previewBreakLength(clips), const Duration(seconds: 45));
      expect(previewBreakLength(const []), const Duration(seconds: 30));
      expect(previewBreakLength([clips.last]), const Duration(seconds: 30));
    });

    test('plays a clip, then holds the next program behind the countdown', () {
      final next = episode('show', 22);
      final first = BreakPreviewController.start(
        channel: channel(),
        next: next,
        clips: [clip('t1', 30)],
        keepDisplayMode: false,
        now: () => now,
      )!;
      expect(first.item.id, 't1');
      expect(first.controller.startsAt, isNull);
      expect(first.controller.upNext?.next?.id, 'show');
      expect(first.controller.upNext?.nextStart?.toUtc(), now.add(const Duration(seconds: 45)));
    });

    test('after the clip, the next program waits for the end of the break', () async {
      var clock = now;
      final first = BreakPreviewController.start(
        channel: channel(),
        next: episode('show', 22),
        clips: [clip('t1', 30)],
        keepDisplayMode: false,
        now: () => clock,
      )!;
      clock = now.add(const Duration(seconds: 30));
      final after = await first.controller.afterProgram(first.item);
      expect(after?.item.id, 'show');
      expect(after?.controller.startsAt?.toUtc(), now.add(const Duration(seconds: 45)));
      expect(after?.controller.upNext, isNull);
    });

    test('without clips, opens straight to the countdown', () {
      final first = BreakPreviewController.start(
        channel: channel(filler: null),
        next: episode('show', 22),
        clips: const [],
        keepDisplayMode: false,
        now: () => now,
      )!;
      expect(first.item.id, 'show');
      expect(first.controller.startsAt?.toUtc(), now.add(const Duration(seconds: 30)));
    });

    test('closes the player a few seconds after the program starts', () {
      fakeAsync((async) {
        final start = DateTime.utc(2026, 12, 18, 10);
        DateTime clock() => start.add(async.elapsed);
        final first = BreakPreviewController.start(
          channel: channel(filler: null),
          next: episode('show', 22),
          clips: const [],
          keepDisplayMode: false,
          programFor: const Duration(seconds: 8),
          now: clock,
        )!;
        var closed = false;
        first.controller.watching(first.item, stop: () => closed = true);
        async.elapse(const Duration(seconds: 37));
        expect(closed, isFalse, reason: '30s countdown + 8s of the program');
        async.elapse(const Duration(seconds: 2));
        expect(closed, isTrue);
      });
    });

    test('closing the player early cancels the close', () {
      fakeAsync((async) {
        final first = BreakPreviewController.start(
          channel: channel(filler: null),
          next: episode('show', 22),
          clips: const [],
          keepDisplayMode: false,
          now: () => DateTime.utc(2026, 12, 18, 10).add(async.elapsed),
        )!;
        var closed = false;
        first.controller.watching(first.item, stop: () => closed = true);
        first.controller.stopped();
        async.elapse(const Duration(minutes: 2));
        expect(closed, isFalse);
      });
    });
  });
}
