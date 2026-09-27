import '../utils/external_ids.dart';
import 'media_item.dart';
import 'media_item_merge.dart';
import 'media_kind.dart';

class MediaCopy {
  const MediaCopy(this.item, {required this.reachable});

  final MediaItem item;
  final bool reachable;

  String? get serverId => item.serverId;
  String get ratingKey => item.id;
  int? get progressMs => item.viewOffsetMs;
  bool get isWatched => item.isWatched;
  int get resolutionHeight => bestResolutionHeight(item);
}

class MergedItem {
  const MergedItem(this.preferred, {this.others = const [], this.identityKeys = const {}});

  final MediaCopy preferred;
  final List<MediaCopy> others;
  final Set<String> identityKeys;

  List<MediaCopy> get copies => [preferred, ...others];

  int? get progressMs {
    int? furthest;
    for (final copy in copies) {
      final progress = copy.progressMs;
      if (progress != null && (furthest == null || progress > furthest)) furthest = progress;
    }
    return furthest;
  }

  bool get isWatched => copies.any((copy) => copy.isWatched);

  MediaItem get displayItem {
    final item = preferred.item;
    final progress = progressMs;
    final withProgress = progress == item.viewOffsetMs ? item : item.copyWith(viewOffsetMs: progress);
    return isWatched && !item.isWatched ? withProgress.withWatchedFlag(true) : withProgress;
  }
}

String? _identityScope(MediaItem item) => switch (item.kind) {
  MediaKind.episode || MediaKind.season || MediaKind.show => 'show',
  MediaKind.movie => 'movie',
  _ => null,
};

String? identityTargetId(MediaItem item) => switch (item.kind) {
  MediaKind.episode => item.grandparentId,
  MediaKind.season => item.grandparentId ?? item.parentId,
  MediaKind.show || MediaKind.movie => item.id,
  _ => null,
};

String? _titleBucket(MediaItem item) {
  final scope = _identityScope(item);
  if (scope == null) return null;
  final title = switch (item.kind) {
    MediaKind.episode || MediaKind.season => item.grandparentTitle ?? item.parentTitle ?? item.title,
    _ => item.title,
  };
  final normalized = title?.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  if (normalized == null || normalized.isEmpty) return null;
  return '$scope:$normalized';
}

Set<String> _sharedTitleBuckets(Iterable<MediaItem> items) {
  final seen = <String>{};
  final shared = <String>{};
  for (final item in items) {
    final bucket = _titleBucket(item);
    if (bucket != null && !seen.add(bucket)) shared.add(bucket);
  }
  return shared;
}

List<MediaItem> itemsNeedingIdentity(List<MediaItem> items) {
  final shared = _sharedTitleBuckets(items);
  return [
    for (final item in items)
      if (shared.contains(_titleBucket(item))) item,
  ];
}

String? _stableGuid(String? guid) {
  final value = guid?.trim();
  if (value == null || value.isEmpty || !value.contains('://') || value.contains('agents.none://')) return null;
  return value.toLowerCase();
}

Set<String> _identityKeys(MediaItem item, ExternalIds? externalIds) {
  final scope = _identityScope(item)!;
  final imdb = externalIds?.imdb?.trim().toLowerCase();
  final tmdb = externalIds?.tmdb;
  final tvdb = externalIds?.tvdb;
  final anidb = externalIds?.anidb;
  final guid = _stableGuid(item.guid);
  return {
    if (imdb != null && imdb.isNotEmpty) '$scope:imdb:$imdb',
    if (tmdb != null) '$scope:tmdb:$tmdb',
    if (tvdb != null) '$scope:tvdb:$tvdb',
    if (anidb != null) '$scope:anidb:$anidb',
    if (guid != null) '${item.kind == MediaKind.episode ? 'episode' : scope}:guid:$guid',
  };
}

MediaCopy _preferLocallyLastPlayed(List<MediaCopy> members, Map<String, int> lastPlayed) {
  var winner = members.first;
  var winnerLastPlayedAt = 0;
  for (final member in members) {
    final itemTs = lastPlayed[member.item.globalKey] ?? 0;
    final seriesKey = member.item.seriesGlobalKey;
    final seriesTs = seriesKey != null ? (lastPlayed[seriesKey] ?? 0) : 0;
    final lastPlayedAt = itemTs > seriesTs ? itemTs : seriesTs;
    if (lastPlayedAt > winnerLastPlayedAt) {
      winner = member;
      winnerLastPlayedAt = lastPlayedAt;
    }
  }
  return winner;
}

bool _sameLeaf(MediaItem a, MediaItem b) {
  if (a.kind != b.kind) return false;
  return switch (a.kind) {
    MediaKind.episode =>
      (_stableGuid(a.guid) != null && _stableGuid(a.guid) == _stableGuid(b.guid)) ||
          (a.parentIndex != null && a.index != null && a.parentIndex == b.parentIndex && a.index == b.index),
    MediaKind.season => a.index != null && a.index == b.index,
    _ => true,
  };
}

List<MergedItem> mergeCopies(
  List<MediaCopy> copies, {
  Map<String, ExternalIds> externalIds = const {},
  Map<String, int> lastPlayed = const {},
}) {
  final shared = _sharedTitleBuckets(copies.map((copy) => copy.item));
  final keyToGroup = <String, int>{};
  final groups = <({Set<String> keys, List<MediaCopy> members})>[];
  for (final copy in copies) {
    final item = copy.item;
    final keys = shared.contains(_titleBucket(item)) ? _identityKeys(item, externalIds[item.globalKey]) : <String>{};
    final joined = keys.map((key) => keyToGroup[key]).nonNulls.firstOrNull;
    if (joined != null) {
      groups[joined].members.add(copy);
      continue;
    }
    for (final key in keys) {
      keyToGroup[key] = groups.length;
    }
    groups.add((keys: keys, members: [copy]));
  }
  return [for (final group in groups) _mergeGroup(group.keys, group.members, lastPlayed)];
}

MergedItem _mergeGroup(Set<String> keys, List<MediaCopy> members, Map<String, int> lastPlayed) {
  final preferred = _preferLocallyLastPlayed(members, lastPlayed);
  return MergedItem(
    preferred,
    others: [
      for (final member in members)
        if (!identical(member, preferred) && _sameLeaf(preferred.item, member.item)) member,
    ],
    identityKeys: keys,
  );
}
