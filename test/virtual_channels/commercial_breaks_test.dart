import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/break_service.dart';
import 'package:plezy/virtual_channels/commercial_breaks.dart';

import '../test_helpers/media_items.dart';

const minute = 60000;

void main() {
  group('a channel profile', () {
    test('takes the decade most of its programs are from', () {
      final profile = channelProfile([
        testMediaItem(id: 'a', year: 1987),
        testMediaItem(id: 'b', year: 1989),
        testMediaItem(id: 'c', year: 1993),
      ]);
      expect(profile.decade, 1980);
    });

    test("is for children when most rated programs carry a children's rating", () {
      final kids = channelProfile([
        testMediaItem(id: 'a', contentRating: 'TV-Y7'),
        testMediaItem(id: 'b', contentRating: 'TV-G'),
        testMediaItem(id: 'c', contentRating: 'TV-14'),
      ]);
      expect(kids.kids, isTrue);
      expect(channelProfile([testMediaItem(id: 'a', contentRating: 'TV-MA')]).kids, isFalse);
    });

    test('knows nothing of a channel with no years or ratings', () {
      final profile = channelProfile([testMediaItem(id: 'a')]);
      expect(profile.decade, isNull);
      expect(profile.kids, isNull);
    });
  });

  group('choosing Archive clips', () {
    final base = Uri.parse('http://media.local:3142');
    var next = 0;
    clip(int? year, List<String> categories) =>
        archiveClipItem(ArchiveClip(id: 'c${next++}', title: 't', durationMs: 60000, year: year, categories: categories), base);
    final june = DateTime(2026, 6, 15);
    final december = DateTime(2026, 12, 15);
    const kids80s = ChannelProfile(decade: 1980, kids: true);

    test('a matched channel airs only its best matches when there are enough', () {
      final best = [for (var i = 0; i < minMatchedClips; i++) clip(1987, ['kids'])];
      final rest = [clip(1993, ['kids']), clip(1987, ['general']), clip(1993, ['general'])];
      expect(chooseArchiveClips([...rest, ...best], matchChannel: true, profile: kids80s, now: june), best);
    });

    test('with too few good matches it widens to the next best, never to nothing', () {
      final sameEra = [clip(1987, ['kids']), clip(1986, ['kids'])];
      final sameAudience = [clip(1993, ['kids'])];
      final other = [clip(1993, ['general'])];
      final chosen = chooseArchiveClips(
        [...other, ...sameAudience, ...sameEra],
        matchChannel: true,
        profile: kids80s,
        now: june,
      );
      // Fewer than minMatchedClips in all, so every tier is used, best first.
      expect(chosen, [...sameEra, ...sameAudience, ...other]);
    });

    test('the same decade counts for more than the same audience', () {
      final era = [for (var i = 0; i < minMatchedClips; i++) clip(1987, ['general'])];
      final audience = [clip(1993, ['kids'])];
      expect(chooseArchiveClips([...audience, ...era], matchChannel: true, profile: kids80s, now: june), era);
    });

    test('a channel that is not for children avoids kids clips', () {
      final grownUp = [for (var i = 0; i < minMatchedClips; i++) clip(null, ['general'])];
      final chosen = chooseArchiveClips(
        [clip(null, ['kids']), ...grownUp],
        matchChannel: true,
        profile: const ChannelProfile(kids: false),
        now: june,
      );
      expect(chosen, grownUp);
    });

    test('Christmas clips air only in December, matched or not', () {
      final xmas = clip(1987, ['christmas', 'kids']);
      final plain = clip(1987, ['kids']);
      expect(chooseArchiveClips([xmas, plain], matchChannel: false, now: june), [plain]);
      expect(chooseArchiveClips([xmas, plain], matchChannel: true, profile: kids80s, now: june), [plain]);
      expect(chooseArchiveClips([xmas, plain], matchChannel: false, now: december), [xmas, plain]);
    });

    test('Anything airs every clip in season', () {
      final clips = [clip(1975, ['general']), clip(1993, ['kids'])];
      expect(chooseArchiveClips(clips, matchChannel: false, profile: kids80s, now: june), clips);
    });

    test('picked categories air only those clips, Christmas included all year', () {
      final games = clip(1990, ['video-games']);
      final xmas = clip(1987, ['christmas']);
      final other = clip(1987, ['kids']);
      expect(
        chooseArchiveClips([games, xmas, other], matchChannel: false, categories: ['video-games', 'christmas'], now: june),
        [games, xmas],
      );
    });

    test('picked categories no clip has fall back to every clip', () {
      final clips = [clip(1987, ['kids'])];
      expect(chooseArchiveClips(clips, matchChannel: false, categories: ['music'], now: june), clips);
    });

    test('the catalog carries each clip year and categories', () {
      final parsed = parseArchiveCatalog({
        'clips': [
          {'id': 'abc123', 'title': 'CBS 1984', 'durationMs': 90000, 'year': 1984, 'categories': ['kids', 7]},
          {'id': 'def456', 'durationMs': 30000},
        ],
      });
      expect(parsed[0].year, 1984);
      expect(parsed[0].categories, ['kids']);
      expect(parsed[1].year, isNull);
      expect(parsed[1].categories, isEmpty);
    });
  });

  group('trusted break marks', () {
    final episode = testMediaItem(id: '12419', kind: MediaKind.episode, durationMs: 22 * minute);
    EpisodeBreakMarks marks(List<int> breaksMs, {int durationMs = 22 * minute}) =>
        EpisodeBreakMarks(durationMs: durationMs, breaksMs: breaksMs);

    test('marks inside the episode are kept, in order', () {
      expect(confidentBreaks(episode, marks([15 * minute, 7 * minute])), [
        const Duration(minutes: 7),
        const Duration(minutes: 15),
      ]);
    });

    test('marks in the opening or closing 12% are credits, not breaks', () {
      // 12% of 22 minutes is 2m38.4s.
      expect(confidentBreaks(episode, marks([2 * minute, 158500, 20 * minute, 1161500])), [
        const Duration(milliseconds: 158500),
        const Duration(milliseconds: 1161500),
      ]);
    });

    test('marks close together are one break', () {
      expect(confidentBreaks(episode, marks([7 * minute, 7 * minute, 7 * minute + 30000, 12 * minute])), [
        const Duration(minutes: 7),
        const Duration(minutes: 12),
      ]);
    });

    test('a different running time means another file: no marks', () {
      expect(confidentBreaks(episode, marks([7 * minute], durationMs: 22 * minute + 1500)), isNotEmpty);
      expect(confidentBreaks(episode, marks([7 * minute], durationMs: 22 * minute + 2500)), isEmpty);
    });

    test('short episodes, movies and other servers are never cut', () {
      final short = testMediaItem(id: 'a', kind: MediaKind.episode, durationMs: 14 * minute);
      expect(confidentBreaks(short, marks([7 * minute], durationMs: 14 * minute)), isEmpty);
      final movie = testMediaItem(id: 'b', kind: MediaKind.movie, durationMs: 22 * minute);
      expect(confidentBreaks(movie, marks([7 * minute])), isEmpty);
      final jellyfin = testMediaItem(
        id: 'c',
        backend: MediaBackend.jellyfin,
        kind: MediaKind.episode,
        durationMs: 22 * minute,
      );
      expect(confidentBreaks(jellyfin, marks([7 * minute])), isEmpty);
      expect(confidentBreaks(episode, null), isEmpty);
    });
  });

  group('parsing', () {
    test('the break feed keeps well-formed episodes only', () {
      final feed = parseBreakFeed({
        'episodes': {
          '12419': {
            'durationMs': 1353332,
            'breaksMs': [855100, 'x', -1],
          },
          'bad': {'durationMs': 'long', 'breaksMs': <int>[]},
          'none': 'nothing',
        },
      });
      expect(feed.keys, ['12419']);
      expect(feed['12419']!.durationMs, 1353332);
      expect(feed['12419']!.breaksMs, [855100]);
      expect(parseBreakFeed('garbage'), isEmpty);
      expect(parseBreakFeed({'episodes': []}), isEmpty);
    });

    test('the clip catalog keeps clips with a safe id and a length', () {
      final clips = parseArchiveCatalog({
        'clips': [
          {'id': 'a1b2', 'title': 'Soda', 'durationMs': 135540, 'size': 71240741},
          {'id': '../etc', 'title': 'Nope', 'durationMs': 1000},
          {'id': 'nolength', 'title': 'Nope'},
          {'id': 'a1b2', 'title': 'Duplicate', 'durationMs': 5},
          {'id': 'untitled', 'durationMs': 30000},
        ],
      });
      expect([for (final c in clips) c.id], ['a1b2', 'untitled']);
      expect(clips.first.title, 'Soda');
      expect(clips.last.title, 'untitled');
    });

    test('an Archive clip streams from the break service and is no server item', () {
      final base = breakServiceBase('http://media.local:3142')!;
      final item = archiveClipItem(const ArchiveClip(id: 'a1b2', title: 'Soda', durationMs: 135540), base);
      expect(isArchiveClip(item), isTrue);
      expect(item.kind, MediaKind.clip);
      expect(item.durationMs, 135540);
      expect(archiveStreamUrl(item), 'http://media.local:3142/clips/a1b2.mp4');
      expect(archiveStreamUrl(testMediaItem(id: 'x')), isNull);
    });
  });

  group('break service address', () {
    test('accepts a base or one of its files, http(s) only', () {
      expect(breakServiceBase('http://media.local:3142').toString(), 'http://media.local:3142');
      expect(breakServiceBase(' http://media.local:3142/breaks.json ').toString(), 'http://media.local:3142');
      expect(breakServiceBase('https://h/ztv/catalog.json').toString(), 'https://h/ztv');
      expect(
        breakServiceUri(breakServiceBase('https://h/ztv/')!, ['prefetch', 'a1']).toString(),
        'https://h/ztv/prefetch/a1',
      );
      expect(breakServiceBase('ftp://media.local'), isNull);
      expect(breakServiceBase('media.local:3142'), isNull);
      expect(breakServiceBase(''), isNull);
      expect(breakServiceBase(null), isNull);
    });

    test('suggests the build default, else the Plex host on the break service port', () {
      expect(
        suggestedBreakServiceUrl(defined: 'http://set.at.build:1', plexHosts: ['10.0.0.2']),
        'http://set.at.build:1',
      );
      expect(suggestedBreakServiceUrl(defined: '', plexHosts: ['10.0.0.2']), 'http://10.0.0.2:3142');
      expect(suggestedBreakServiceUrl(defined: ' ', plexHosts: const []), isNull);
    });
  });

  group('BreakService', () {
    final base = Uri.parse('http://media.local:3142');
    late DateTime now;
    late List<String> requests;
    late http.Response Function(http.Request) respond;

    BreakService service() => BreakService(
      client: MockClient((request) async {
        requests.add(request.url.path);
        return respond(request);
      }),
      now: () => now,
    );

    setUp(() {
      now = DateTime.utc(2026, 12, 19, 20);
      requests = [];
      respond = (request) => http.Response(
        jsonEncode({
          'episodes': {
            '1': {
              'durationMs': 1320000,
              'breaksMs': [420000],
            },
          },
          'clips': [
            {'id': 'a1', 'title': 'Soda', 'durationMs': 60000},
          ],
        }),
        200,
      );
    });

    test('caches answers for a while, then asks again', () async {
      final s = service();
      expect((await s.marks(base)).keys, ['1']);
      expect((await s.marks(base)).keys, ['1']);
      expect(requests, ['/breaks.json']);
      now = now.add(const Duration(minutes: 31));
      await s.marks(base);
      expect(requests, ['/breaks.json', '/breaks.json']);
    });

    test('keeps the last good answer when the service fails, and empty when it never answered', () async {
      final s = service();
      await s.marks(base);
      respond = (_) => http.Response('down', 503);
      now = now.add(const Duration(minutes: 31));
      expect((await s.marks(base)).keys, ['1']);
      final fresh = service();
      expect(await fresh.marks(base), isEmpty);
      expect(await fresh.archiveClips(base), isEmpty);
    });

    test('nonsense or an unreachable service means no marks, never an error', () async {
      respond = (_) => http.Response('<html>', 200);
      expect(await service().marks(base), isEmpty);
      final unreachable = BreakService(client: MockClient((_) => throw http.ClientException('no route')));
      expect(await unreachable.marks(base), isEmpty);
    });

    test('Archive clips become playable items', () async {
      final clips = await service().archiveClips(base);
      expect(clips.single.title, 'Soda');
      expect(archiveStreamUrl(clips.single), 'http://media.local:3142/clips/a1.mp4');
      expect(requests, ['/catalog.json']);
    });

    test('asks to cache each clip once a while', () async {
      final s = service();
      s
        ..prefetch(base, 'a1')
        ..prefetch(base, 'a1')
        ..prefetch(base, 'b2');
      await Future<void>.delayed(Duration.zero);
      expect(requests, ['/prefetch/a1', '/prefetch/b2']);
    });
  });
}
