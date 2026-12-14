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
}
