import 'package:collection/collection.dart';

import '../data/ducet_order.dart';
import '../i18n/strings.g.dart';
import 'library_first_character.dart';
import 'library_query.dart';
import 'media_backend.dart';
import 'media_item.dart';
import 'media_kind.dart';
import 'media_library.dart';
import 'merged_item.dart';

class MergedLibrary extends MediaLibrary {
  MergedLibrary._(this.members, {required super.title})
    : super(
        id: 'merged:${members.first.kind.id}',
        backend: MediaBackend.plex,
        kind: members.first.kind,
        defaultBrowseKinds: members.first.defaultBrowseKinds,
      );

  final List<MediaLibrary> members;
}

String? _mergedTitle(MediaKind kind) => switch (kind) {
  MediaKind.movie => t.libraries.groupings.movies,
  MediaKind.show => t.libraries.groupings.shows,
  MediaKind.artist => t.downloads.music,
  _ => null,
};

bool _isMergeable(MediaLibrary library) =>
    library.backend == MediaBackend.plex && !library.isShared && _mergedTitle(library.kind) != null;

List<MediaLibrary> mergeLibrariesByKind(List<MediaLibrary> libraries) {
  final groups = <MediaKind, List<MediaLibrary>>{};
  for (final library in libraries) {
    if (_isMergeable(library)) groups.putIfAbsent(library.kind, () => []).add(library);
  }
  return [
    for (final library in libraries)
      if (!_isMergeable(library))
        library
      else if (identical(groups[library.kind]!.first, library))
        groups[library.kind]!.length == 1
            ? library
            : MergedLibrary._(groups[library.kind]!, title: _mergedTitle(library.kind)!),
  ];
}

List<MediaLibrary> expandMergedLibraries(List<MediaLibrary> libraries) => [
  for (final library in libraries) ...(library is MergedLibrary ? library.members : [library]),
];

List<MediaItem> mergeLibraryUnion(List<List<MediaItem>> memberItems, {LibrarySort? sort, bool? watched}) {
  final longest = memberItems.map((items) => items.length).maxOrNull ?? 0;
  final interleaved = [
    for (var i = 0; i < longest; i++)
      for (final items in memberItems)
        if (i < items.length) items[i],
  ];
  final compare = _comparator(sort ?? const LibrarySort(field: 'titleSort', direction: LibrarySortDirection.ascending));
  if (compare != null) mergeSort(interleaved, compare: compare);
  final titles = mergeCopies([for (final item in interleaved) MediaCopy(item, reachable: true)]);
  return [
    for (final title in titles)
      if (watched == null || title.isWatched == watched) title.displayItem,
  ];
}

List<LibraryFirstCharacter> unionFirstCharacters(List<MediaItem> items) {
  final sizes = <String, int>{};
  for (final item in items) {
    final bucket = _titleBucket(_sortTitle(item));
    sizes[bucket] = (sizes[bucket] ?? 0) + 1;
  }
  return [
    for (final MapEntry(key: bucket, value: size) in sizes.entries)
      LibraryFirstCharacter(key: bucket, title: bucket, size: size),
  ];
}

Comparator<MediaItem>? _comparator(LibrarySort sort) {
  final descending = sort.direction == LibrarySortDirection.descending;
  Comparator<MediaItem> by(Comparable<dynamic>? Function(MediaItem item) key) => (a, b) {
    final x = key(a);
    final y = key(b);
    if (x == null || y == null) return x == null ? (y == null ? 0 : 1) : -1;
    return descending ? y.compareTo(x) : x.compareTo(y);
  };
  return switch (sort.field) {
    'titleSort' || 'title' => descending ? (a, b) => _compareTitles(b, a) : _compareTitles,
    'year' => by((item) => item.year),
    'originallyAvailableAt' => by((item) => item.originallyAvailableAt),
    'addedAt' => by((item) => item.addedAt),
    'updatedAt' => by((item) => item.updatedAt),
    'lastViewedAt' => by((item) => item.lastViewedAt),
    'viewCount' => by((item) => item.viewCount),
    'rating' => by((item) => item.rating),
    'userRating' => by((item) => item.userRating),
    'duration' => by((item) => item.durationMs),
    'contentRating' => by((item) => item.contentRating),
    _ => null,
  };
}

String _sortTitle(MediaItem item) => item.titleSort ?? item.title ?? '';

final _letter = RegExp(r'^\p{L}$', unicode: true);

String _titleBucket(String title) {
  if (title.isEmpty) return '#';
  final first = String.fromCharCode(title.runes.first).toUpperCase();
  return _letter.hasMatch(first) ? first : '#';
}

int _compareTitles(MediaItem a, MediaItem b) {
  final x = _sortTitle(a);
  final y = _sortTitle(b);
  final byBucket = ducetCompare(_titleBucket(x), _titleBucket(y));
  return byBucket != 0 ? byBucket : x.toLowerCase().compareTo(y.toLowerCase());
}
