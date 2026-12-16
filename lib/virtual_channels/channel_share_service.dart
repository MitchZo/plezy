/// Making and reading channel files with this TV's channels and servers.
library;

import 'dart:async';

import 'package:uuid/uuid.dart';

import '../media/media_item.dart';
import '../utils/app_logger.dart';
import 'channel_share.dart';
import 'virtual_channel.dart';
import 'virtual_channels_provider.dart';

/// Every channel of [provider] as a channel file, with each show's and
/// movie's year where its server answers (so another TV can tell remakes
/// apart).
Future<String> exportChannelFile(VirtualChannelsProvider provider) async {
  final channels = provider.channels;
  final refs = referencesOf(channels);
  final titled = <SharedRef, SharedTitle>{};
  final entries = refs.entries.toList();
  for (var i = 0; i < entries.length; i += 8) {
    await Future.wait([
      for (final MapEntry(key: ref, value: title) in entries.skip(i).take(8))
        () async {
          titled[ref] = await _withYear(provider, ref, title);
        }(),
    ]);
  }
  return encodeChannelFile(channels, titled);
}

Future<SharedTitle> _withYear(VirtualChannelsProvider provider, SharedRef ref, SharedTitle title) async {
  if (title.kind != SharedKind.show && title.kind != SharedKind.movie) return title;
  final client = provider.clientFor(ref.serverId);
  if (client == null) return title;
  try {
    final item = await client.fetchItem(ref.id).timeout(const Duration(seconds: 8));
    if (item == null) return title;
    final name = item.title?.trim();
    return SharedTitle(kind: title.kind, title: name == null || name.isEmpty ? title.title : name, year: item.year);
  } catch (e) {
    appLogger.d('Virtual channels: no year for ${title.title} in the channel file', error: e);
    return title;
  }
}

/// The channels of [file] matched to [provider]'s servers. This TV's own
/// titles are listed only when the file names another TV's servers.
Future<List<ImportedChannel>> matchChannelFileHere(VirtualChannelsProvider provider, ChannelFile file) async {
  final own = {
    for (final ref in file.titles.keys) if (provider.clientFor(ref.serverId) != null) ref.serverId,
    // References the file has no title for still count when they are ours.
    for (final channel in file.channels) ..._serverIdsIn(channel).where((id) => provider.clientFor(id) != null),
  };
  final needsMatching = file.titles.keys.any((ref) => !own.contains(ref.serverId));
  final TitleMatcher matcher = needsMatching ? titleMatcher(await _titlesHere(provider)) : (SharedTitle _) => null;
  const uuid = Uuid();
  return matchChannelFile(file, ownServers: own, match: matcher, newId: uuid.v4);
}

Iterable<String> _serverIdsIn(Object? node) sync* {
  if (node is Map) {
    if (node['serverId'] case final String id) yield id;
    for (final value in node.values) {
      yield* _serverIdsIn(value);
    }
  } else if (node is List) {
    for (final value in node) {
      yield* _serverIdsIn(value);
    }
  }
}

/// Every show, movie, collection and playlist on this TV's servers.
Future<List<(SharedTitle, SharedRef)>> _titlesHere(VirtualChannelsProvider provider) async {
  final (shows, movies, collections) = await (
    provider.allShows().catchError((Object _) => <MediaItem>[]),
    provider.allMovies().catchError((Object _) => <MediaItem>[]),
    provider.allCollections().catchError((Object _) => <({CollectionSource source, String server})>[]),
  ).wait;
  (SharedTitle, SharedRef)? titleOf(MediaItem item, SharedKind kind) {
    final serverId = item.serverId;
    final title = item.title;
    if (serverId == null || title == null) return null;
    return (SharedTitle(kind: kind, title: title, year: item.year), (serverId: serverId, id: item.id));
  }

  return [
    for (final show in shows) ?titleOf(show, .show),
    for (final movie in movies) ?titleOf(movie, .movie),
    for (final (:source, server: _) in collections)
      (
        SharedTitle(kind: source.isPlaylist ? .playlist : .collection, title: source.title),
        (serverId: source.serverId, id: source.itemId),
      ),
  ];
}

/// Save [channels] (already numbered) on this TV.
Future<void> addImportedChannels(VirtualChannelsProvider provider, List<VirtualChannel> channels) async {
  for (final channel in channels) {
    await provider.save(channel);
  }
}
