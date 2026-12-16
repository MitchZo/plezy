/// Channel files: channels saved to share with someone else or to keep as a
/// backup, and added back on any TV.
///
/// A file holds each channel as the app stores it, plus what every show,
/// movie, collection and playlist it uses is called (title and year). On
/// import, anything on one of this TV's own servers is kept as it is; the
/// rest is matched by title to this TV's libraries, and what is not found is
/// left out and listed.
library;

import 'dart:convert';

import 'lineup_resolver.dart' show normalizedTitle;
import 'virtual_channel.dart';

/// The `format` of a channel file.
const channelFileFormat = 'ztv-channels';

/// The newest channel file version this app reads and writes.
const channelFileVersion = 1;

/// What a reference in a channel points at.
enum SharedKind {
  show('show'),
  movie('movie'),
  collection('collection'),
  playlist('playlist');

  const SharedKind(this.id);

  final String id;

  static SharedKind? fromId(Object? id) => values.where((k) => k.id == id).firstOrNull;
}

/// A show, movie, collection or playlist on one server, as a channel uses it.
typedef SharedRef = ({String serverId, String id});

/// What a [SharedRef] is called, so another TV can find its own copy.
class SharedTitle {
  const SharedTitle({required this.kind, required this.title, this.year});

  final SharedKind kind;
  final String title;
  final int? year;

  Map<String, Object?> toJson() => {'kind': kind.id, 'title': title, 'year': ?year};

  static SharedTitle? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = SharedKind.fromId(json['kind']);
    final title = json['title'];
    if (kind == null || title is! String || title.trim().isEmpty) return null;
    final year = json['year'];
    return SharedTitle(kind: kind, title: title, year: year is num ? year.toInt() : null);
  }
}

String _refKey(SharedRef ref) => '${ref.serverId}|${ref.id}';

SharedRef? _refFromKey(String key) {
  final bar = key.indexOf('|');
  if (bar <= 0 || bar == key.length - 1) return null;
  return (serverId: key.substring(0, bar), id: key.substring(bar + 1));
}

/// Every show, movie, collection and playlist [channels] use, with the
/// title the channel already knows (which may be empty, for shows left out
/// of a rule).
Map<SharedRef, SharedTitle> referencesOf(List<VirtualChannel> channels) =>
    referencesIn([for (final channel in channels) channel.toJson()]);

/// [referencesOf] for channels as stored (JSON), e.g. read from a file.
Map<SharedRef, SharedTitle> referencesIn(Iterable<Object?> channels) {
  final found = <SharedRef, SharedTitle>{};
  void walk(Object? node) {
    if (node is Map) {
      final serverId = node['serverId'];
      if (serverId is String && serverId.isNotEmpty) {
        final title = node['title'] is String ? node['title'] as String : '';
        if (node['type'] == 'show' && node['showId'] is String) {
          found[(serverId: serverId, id: node['showId'] as String)] = SharedTitle(kind: .show, title: title);
        } else if (node['type'] == 'movie' && node['movieId'] is String) {
          found[(serverId: serverId, id: node['movieId'] as String)] = SharedTitle(kind: .movie, title: title);
        } else if (node['itemId'] is String) {
          found[(serverId: serverId, id: node['itemId'] as String)] = SharedTitle(
            kind: node['isPlaylist'] == true ? .playlist : .collection,
            title: title,
          );
        }
      }
      final excluded = node['excludedShowIds'];
      if (excluded is List) {
        for (final key in excluded.whereType<String>()) {
          if (_globalKeyRef(key) case final ref?) {
            found.putIfAbsent(ref, () => const SharedTitle(kind: .show, title: ''));
          }
        }
      }
      node.values.forEach(walk);
    } else if (node is List) {
      node.forEach(walk);
    }
  }

  channels.forEach(walk);
  return found;
}

/// A show's global key (`serverId:showId`) as a reference.
SharedRef? _globalKeyRef(String key) {
  final colon = key.indexOf(':');
  if (colon <= 0 || colon == key.length - 1) return null;
  return (serverId: key.substring(0, colon), id: key.substring(colon + 1));
}

/// [channels] as a channel file. [titles] names each reference (see
/// [referencesOf]), filled in with years where the servers gave them.
String encodeChannelFile(List<VirtualChannel> channels, Map<SharedRef, SharedTitle> titles, {DateTime? now}) =>
    const JsonEncoder.withIndent('  ').convert({
      'format': channelFileFormat,
      'version': channelFileVersion,
      'exported': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'titles': {
        for (final MapEntry(key: ref, value: title) in titles.entries)
          if (title.title.trim().isNotEmpty) _refKey(ref): title.toJson(),
      },
      'channels': [for (final channel in channels) channel.toJson()],
    });

/// Why a file could not be read.
class ChannelFileException implements Exception {
  const ChannelFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A channel file, read.
class ChannelFile {
  const ChannelFile({required this.channels, required this.titles});

  /// Each channel as stored, not yet matched to this TV's servers.
  final List<Map<String, Object?>> channels;
  final Map<SharedRef, SharedTitle> titles;

  /// Read [text] as a channel file. Throws [ChannelFileException] when it is
  /// not one, or is from a newer app.
  factory ChannelFile.parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const ChannelFileException('not a channel file');
    }
    if (json is! Map || json['format'] != channelFileFormat) {
      throw const ChannelFileException('not a channel file');
    }
    final version = json['version'];
    if (version is! num || version > channelFileVersion) {
      throw const ChannelFileException('made by a newer version of the app');
    }
    final rawTitles = json['titles'];
    final rawChannels = json['channels'];
    final channels = [
      if (rawChannels is List)
        for (final channel in rawChannels)
          if (channel is Map && channel['name'] is String) channel.cast<String, Object?>(),
    ];
    return ChannelFile(
      titles: {
        // What the channels themselves call each title, for a file that
        // lists none (the channel hub's backups) or misses some; the list's
        // own entries, with years, win.
        for (final MapEntry(:key, :value) in referencesIn(channels).entries)
          if (value.title.trim().isNotEmpty) key: value,
        if (rawTitles is Map)
          for (final MapEntry(:key, :value) in rawTitles.entries)
            if (key is String)
              if ((_refFromKey(key), SharedTitle.fromJson(value)) case (final ref?, final title?)) ref: title,
      },
      channels: channels,
    );
  }
}

/// Finds this TV's own copy of a title from another TV's servers.
typedef TitleMatcher = SharedRef? Function(SharedTitle title);

/// One channel from a file, matched to this TV's servers.
class ImportedChannel {
  const ImportedChannel({required this.channel, required this.found, required this.missing});

  /// Ready to save: a new id; the number from the file, which the caller
  /// may change when it is taken.
  final VirtualChannel channel;

  /// How many of its shows, movies, collections and playlists were found.
  final int found;

  /// The titles not found on this TV's servers, left out of the channel.
  final List<String> missing;
}

/// The channels of [file], matched to this TV: a reference to one of
/// [ownServers] stays as it is; any other is looked up with [match] by its
/// title, and left out when it is not found. [newId] names each channel.
List<ImportedChannel> matchChannelFile(
  ChannelFile file, {
  required Set<String> ownServers,
  required TitleMatcher match,
  required String Function() newId,
}) {
  // One lookup per reference, shared by every channel that uses it.
  final resolved = <SharedRef, SharedRef?>{};
  SharedRef? resolve(SharedRef ref) => resolved.putIfAbsent(ref, () {
    if (ownServers.contains(ref.serverId)) return ref;
    final title = file.titles[ref];
    return title == null ? null : match(title);
  });

  return [
    for (final json in file.channels)
      () {
        var found = 0;
        final missing = <String>{};
        String nameOf(SharedRef ref, String fallback) {
          final title = file.titles[ref]?.title ?? '';
          return title.trim().isNotEmpty ? title : fallback;
        }

        final rewritten = _rewrite(json, (ref, {required bool counts, String fallback = ''}) {
          final to = resolve(ref);
          if (counts) {
            if (to != null) {
              found++;
            } else {
              final name = nameOf(ref, fallback);
              if (name.trim().isNotEmpty) missing.add(name);
            }
          }
          return to;
        }, ownServers);
        final map = (rewritten is Map ? rewritten : json).cast<String, Object?>();
        final channel = VirtualChannel.fromJson({...map, 'id': newId()});
        return ImportedChannel(channel: channel, found: found, missing: missing.toList()..sort());
      }(),
  ];
}

/// Marks a part of a channel to leave out (a source whose title was not
/// found): the list holding it drops it.
const _drop = Object();

typedef _Resolve = SharedRef? Function(SharedRef ref, {required bool counts, String fallback});

Object? _rewrite(Object? node, _Resolve resolve, Set<String> ownServers) {
  if (node is List) {
    return [
      for (final item in node)
        if (_rewrite(item, resolve, ownServers) case final value when !identical(value, _drop)) value,
    ];
  }
  if (node is! Map) return node;
  final map = <String, Object?>{for (final MapEntry(:key, :value) in node.entries) '$key': value};

  // A reference to one server's show, movie, collection or playlist.
  final serverId = map['serverId'];
  final title = map['title'] is String ? map['title'] as String : '';
  String? idKey;
  if (serverId is String) {
    if (map['type'] == 'show' && map['showId'] is String) {
      idKey = 'showId';
    } else if (map['type'] == 'movie' && map['movieId'] is String) {
      idKey = 'movieId';
    } else if (map['itemId'] is String) {
      idKey = 'itemId';
    }
  }
  if (idKey != null) {
    final ref = (serverId: serverId as String, id: map[idKey] as String);
    final to = resolve(ref, counts: true, fallback: title);
    if (to == null) return _drop;
    map['serverId'] = to.serverId;
    map[idKey] = to.id;
    // Single episodes left out by their ids mean nothing on another server.
    if (to != ref && map['episodes'] is Map) {
      final episodes = Map<String, Object?>.of((map['episodes'] as Map).cast<String, Object?>())
        ..remove('excludedEpisodeIds');
      map['episodes'] = episodes;
    }
  }

  // A rule's shows left out, by global key.
  if (map['excludedShowIds'] case final List excluded) {
    map['excludedShowIds'] = [
      for (final key in excluded.whereType<String>())
        if (_globalKeyRef(key) case final ref?)
          if (resolve(ref, counts: false) case final to?) '${to.serverId}:${to.id}',
    ];
  }

  // A rule limited to servers: keep this TV's own, or every server.
  if (map['serverIds'] case final List servers) {
    map['serverIds'] = [for (final id in servers.whereType<String>()) if (ownServers.contains(id)) id];
  }

  for (final key in map.keys.toList()) {
    if (key == 'excludedShowIds' || key == 'serverIds') continue;
    final value = map[key];
    if (value is Map || value is List) {
      final next = _rewrite(value, resolve, ownServers);
      // A part that cannot stand without its source goes with it (a
      // marathon whose collection was not found, say).
      if (identical(next, _drop)) return _drop;
      map[key] = next;
    }
  }
  return map;
}

/// A matcher over this TV's titles: the same title and year, or, when a year
/// is missing on either side or no copy has that year, the same title alone.
TitleMatcher titleMatcher(Iterable<(SharedTitle, SharedRef)> available) {
  final byTitleYear = <String, SharedRef>{};
  final byTitle = <String, SharedRef>{};
  String kindOf(SharedKind kind) => kind == SharedKind.playlist ? 'collection' : kind.id;
  for (final (title, ref) in available) {
    final name = normalizedTitle(title.title);
    if (name.isEmpty) continue;
    final kind = kindOf(title.kind);
    if (title.year != null) byTitleYear.putIfAbsent('$kind|$name|${title.year}', () => ref);
    byTitle.putIfAbsent('$kind|$name', () => ref);
  }
  return (wanted) {
    final name = normalizedTitle(wanted.title);
    if (name.isEmpty) return null;
    final kind = kindOf(wanted.kind);
    if (wanted.year != null) {
      if (byTitleYear['$kind|$name|${wanted.year}'] case final ref?) return ref;
    }
    return byTitle['$kind|$name'];
  };
}

/// [imported] numbered so none takes a number already in [taken] or another
/// imported channel's: a channel keeps its number when it is free, otherwise
/// it gets the next free one.
List<VirtualChannel> numberImported(List<VirtualChannel> imported, Iterable<int> taken) {
  final used = {...taken};
  final result = <VirtualChannel>[];
  for (final channel in imported) {
    var number = channel.number;
    if (used.contains(number)) {
      number = (used.isEmpty ? 100 : used.reduce((a, b) => a > b ? a : b)) + 1;
    }
    used.add(number);
    result.add(channel.number == number ? channel : channel.copyWith(number: number));
  }
  return result;
}
