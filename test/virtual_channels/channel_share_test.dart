import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/virtual_channels/channel_share.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

void main() {
  final channel = VirtualChannel(
    id: 'c1',
    number: 105,
    name: 'Comedy',
    lineup: const ContentPool(
      sources: [
        ShowSource(
          serverId: 'mine',
          showId: 's1',
          title: 'Seinfeld',
          episodes: EpisodeFilter(seasonFrom: 2, excludedEpisodeIds: ['e9']),
        ),
        ShowSource(serverId: 'mine', showId: 's2', title: 'Cheers'),
        MovieSource(serverId: 'mine', movieId: 'm1', title: 'Airplane!'),
      ],
    ),
  );

  ChannelFile fileOf(List<VirtualChannel> channels) {
    final refs = referencesOf(channels);
    final titled = {
      for (final MapEntry(key: ref, value: title) in refs.entries)
        ref: SharedTitle(kind: title.kind, title: title.title, year: title.title == 'Airplane!' ? 1980 : null),
    };
    return ChannelFile.parse(encodeChannelFile(channels, titled));
  }

  test('on the same servers, a channel comes back as it was', () {
    final imported = matchChannelFile(fileOf([channel]), ownServers: {'mine'}, match: (_) => null, newId: () => 'new');
    final result = imported.single;
    expect(result.channel.id, 'new');
    expect(result.channel.lineup.toJson(), channel.lineup.toJson());
    expect(result.found, 3);
    expect(result.missing, isEmpty);
  });

  test("on a friend's servers, titles are matched and the rest listed as missing", () {
    final friends = titleMatcher([
      (const SharedTitle(kind: .show, title: 'Seinfeld'), (serverId: 'theirs', id: 'x1')),
      (const SharedTitle(kind: .movie, title: 'Airplane', year: 1980), (serverId: 'theirs', id: 'x2')),
    ]);
    final result = matchChannelFile(fileOf([channel]), ownServers: {'theirs'}, match: friends, newId: () => 'n')
        .single;
    final sources = result.channel.lineup.sources;
    expect(sources, hasLength(2));
    final show = sources.first as ShowSource;
    expect((show.serverId, show.showId), ('theirs', 'x1'));
    // The season range still applies; single episodes left out by id do not.
    expect(show.episodes.seasonFrom, 2);
    expect(show.episodes.excludedEpisodeIds, isEmpty);
    final movie = sources.last as MovieSource;
    expect((movie.serverId, movie.movieId), ('theirs', 'x2'));
    expect(result.found, 2);
    expect(result.missing, ['Cheers']);
  });

  test('a file from a newer app, or not a channel file, is refused', () {
    expect(() => ChannelFile.parse('{"format":"ztv-channels","version":99}'), throwsA(isA<ChannelFileException>()));
    expect(() => ChannelFile.parse('hello'), throwsA(isA<ChannelFileException>()));
  });

  test('imported channels keep free numbers and move off taken ones', () {
    VirtualChannel numbered(int n) => VirtualChannel(id: '$n', number: n, name: '$n', lineup: const ContentPool());
    final result = numberImported([numbered(105), numbered(120)], [101, 105]);
    expect([for (final c in result) c.number], [106, 120]);
  });

  test("a file without titles (a hub backup) is matched by the channels' own titles", () {
    final backup = jsonEncode({
      'format': channelFileFormat,
      'version': channelFileVersion,
      'titles': <String, Object?>{},
      'channels': [channel.toJson()],
      'hub': {'rev': 7, 'playout': <String, Object?>{}},
    });
    final file = ChannelFile.parse(backup);
    expect(file.titles[(serverId: 'mine', id: 's2')]?.title, 'Cheers');
    final friends = titleMatcher([
      (const SharedTitle(kind: .show, title: 'Cheers'), (serverId: 'theirs', id: 'y2')),
    ]);
    final result = matchChannelFile(file, ownServers: {'theirs'}, match: friends, newId: () => 'n').single;
    final show = result.channel.lineup.sources.single as ShowSource;
    expect((show.serverId, show.showId), ('theirs', 'y2'));
  });
}
