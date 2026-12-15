import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/virtual_channels/ui/add_to_channel.dart';
import 'package:plezy/virtual_channels/virtual_channel.dart';

import '../test_helpers/media_items.dart';

MediaItem show(String id) => testMediaItem(id: id, title: 'Show $id', kind: MediaKind.show, serverId: 's1');

MediaItem movie(String id) => testMediaItem(id: id, title: 'Movie $id', kind: MediaKind.movie, serverId: 's1');

VirtualChannel channel(String id, int number, List<PoolSource> sources, {ChannelKind? kind}) => VirtualChannel(
  id: id,
  number: number,
  name: 'Channel $number',
  kind: kind,
  lineup: ContentPool(sources: sources),
);

void main() {
  final oneShow = channel('a', 101, const [ShowSource(serverId: 's1', showId: '1', title: 'Show 1')]);
  final movies = channel('b', 102, const [MovieSource(serverId: 's1', movieId: '9', title: 'Movie 9')]);
  final seasonal = channel('c', 103, const [], kind: ChannelKind.seasonal);

  test('a show can join show channels, a movie movie channels', () {
    final all = [oneShow, movies, seasonal];
    expect(channelsFor(show('2'), all).map((c) => c.id), ['a']);
    expect(channelsFor(movie('8'), all).map((c) => c.id), ['b']);
  });

  test('adding a second show makes a one-show channel a channel of shows', () {
    final updated = withTitle(oneShow, show('2'))!;
    expect(updated.effectiveKind, ChannelKind.shows);
    expect(updated.lineup.sources, hasLength(2));
    expect(withTitle(oneShow, show('1')), isNull);
  });

  test('a new channel takes the next number and the title', () {
    final made = channelOf(movie('8'), [oneShow, movies]);
    expect(made.number, 103);
    expect(made.name, 'Movie 8');
    expect(made.effectiveKind, ChannelKind.pickedMovies);
  });
}
