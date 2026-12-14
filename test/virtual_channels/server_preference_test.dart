import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_version.dart';
import 'package:plezy/virtual_channels/lineup_resolver.dart';
import 'package:plezy/virtual_channels/server_preference.dart';

import '../test_helpers/media_items.dart';

MediaItem _episode(String id, {int? height, String? resolution, int? bitrate}) => testMediaItem(
  id: id,
  kind: MediaKind.episode,
  mediaVersions: [MediaVersion(id: 'v$id', height: height, videoResolution: resolution, bitrate: bitrate)],
);

ShowCopy _copy(String server, {required int episodes, required int height, bool local = false}) => (
  show: testMediaItem(id: 'show-$server', kind: MediaKind.show, title: 'Cheers', serverId: server),
  episodes: [for (var i = 0; i < episodes; i++) _episode('$server-$i', height: height)],
  local: local,
);

void main() {
  group('isLocalNetworkHost', () {
    test('private addresses and LAN names are local', () {
      for (final host in ['192.168.1.5', '10.0.0.2', '172.20.1.1', 'localhost', 'nas', 'plex.local', '[fe80::1]']) {
        expect(isLocalNetworkHost(host), isTrue, reason: host);
      }
    });

    test('a plex.direct name is local when it encodes a private address', () {
      expect(isLocalNetworkHost('192-168-1-5.0123456789abcdef.plex.direct'), isTrue);
      expect(isLocalNetworkHost('203-0-113-7.0123456789abcdef.plex.direct'), isFalse);
    });

    test('public addresses and names are not local', () {
      for (final host in ['203.0.113.7', 'plex.example.com', '8.8.8.8']) {
        expect(isLocalNetworkHost(host), isFalse, reason: host);
      }
    });
  });

  test('itemQuality ranks height, then bitrate, and reads resolution labels', () {
    expect(itemQuality(_episode('a', resolution: '4k')), greaterThan(itemQuality(_episode('b', height: 1080))));
    expect(
      itemQuality(_episode('c', height: 1080, bitrate: 9000)),
      greaterThan(itemQuality(_episode('d', height: 1080, bitrate: 4000))),
    );
    expect(itemQuality(testMediaItem(id: 'e')), 0);
  });

  group('preferredShowCopy', () {
    test('a local copy wins over a better remote one', () {
      final chosen = preferredShowCopy([
        _copy('remote', episodes: 10, height: 2160),
        _copy('home', episodes: 10, height: 720, local: true),
      ]);
      expect(chosen?.show.serverId, 'home');
    });

    test('without a local copy, the best picture wins', () {
      final chosen = preferredShowCopy([
        _copy('a', episodes: 10, height: 720),
        _copy('b', episodes: 10, height: 1080),
      ]);
      expect(chosen?.show.serverId, 'b');
    });

    test('a copy missing many episodes is passed over', () {
      final chosen = preferredShowCopy([
        _copy('full', episodes: 100, height: 1080),
        _copy('partial', episodes: 20, height: 2160),
      ]);
      expect(chosen?.show.serverId, 'full');
    });

    test('among several local copies, the best picture wins', () {
      final chosen = preferredShowCopy([
        _copy('nas', episodes: 10, height: 720, local: true),
        _copy('pc', episodes: 10, height: 1080, local: true),
        _copy('remote', episodes: 10, height: 2160),
      ]);
      expect(chosen?.show.serverId, 'pc');
    });
  });

  test('sameTitleKey matches across servers despite case and punctuation', () {
    final plex = testMediaItem(id: '1', title: "Grey's Anatomy", year: 2005, serverId: 'plex');
    final jellyfin = testMediaItem(id: '2', title: 'greys anatomy', year: 2005, serverId: 'jf');
    final other = testMediaItem(id: '3', title: "Grey's Anatomy", year: 2025, serverId: 'jf');
    expect(sameTitleKey(plex), sameTitleKey(jellyfin));
    expect(sameTitleKey(plex), isNot(sameTitleKey(other)));
    expect(sameTitleKey(testMediaItem(id: '4', title: 'The Office!', year: 2005)), 'the office|2005');
    expect(sameTitleKey(jellyfin), 'greys anatomy|2005');
  });

  group('quick start', () {
    MediaItem movie(String id, List<MediaVersion> versions) =>
        testMediaItem(id: id, title: 'Heat', mediaVersions: versions);

    test('the lightest HD version is picked; SD only when nothing is HD', () {
      final item = movie('m', const [
        MediaVersion(id: '4k', height: 2160, bitrate: 60000),
        MediaVersion(id: 'sd', height: 480, bitrate: 1500),
        MediaVersion(id: 'hd', height: 1080, bitrate: 8000),
      ]);
      expect(quickStartVersion(item)?.index, 2);
      expect(quickStartVersion(item)?.version.id, 'hd');

      final sdOnly = movie('s', const [
        MediaVersion(id: 'a', height: 480, bitrate: 2000),
        MediaVersion(id: 'b', videoResolution: 'sd', bitrate: 1200),
      ]);
      expect(quickStartVersion(sdOnly)?.version.id, 'b');
      expect(quickStartVersion(movie('u', const [MediaVersion(id: 'x', height: 1080)])), isNull);
    });

    test('between servers away from home the lighter copy wins; local still comes first', () {
      final heavy = movie('heavy', const [MediaVersion(id: 'h', height: 2160, bitrate: 60000)]);
      final light = movie('light', const [MediaVersion(id: 'l', height: 1080, bitrate: 6000)]);
      expect(
        isPreferredCopy(light, candidateLocal: false, current: heavy, currentLocal: false, goal: CopyGoal.quickStart),
        isTrue,
      );
      expect(isPreferredCopy(light, candidateLocal: false, current: heavy, currentLocal: false), isFalse);
      expect(
        isPreferredCopy(light, candidateLocal: false, current: heavy, currentLocal: true, goal: CopyGoal.quickStart),
        isFalse,
      );
    });

    test('a show copy from away is chosen by its lighter episodes', () {
      ShowCopy copy(String server, int bitrate) => (
        show: testMediaItem(id: 'show-$server', kind: MediaKind.show, title: 'Cheers', serverId: server),
        episodes: [for (var i = 0; i < 4; i++) _episode('$server-$i', height: 1080, bitrate: bitrate)],
        local: false,
      );
      final copies = [copy('big', 20000), copy('small', 5000)];
      expect(preferredShowCopy(copies, goal: CopyGoal.quickStart)?.show.id, 'show-small');
      expect(preferredShowCopy(copies)?.show.id, 'show-big');
    });
  });
}
