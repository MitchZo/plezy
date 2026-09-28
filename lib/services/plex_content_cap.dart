import '../media/library_query.dart';
import '../media/media_item.dart';
import '../media/media_kind.dart';
import '../models/plex/plex_restriction.dart';

enum CapReach { listed, opened }

bool capAdmits(PlexRestrictionLevel level, MediaItem item, CapReach reach) => switch (item.kind) {
  MediaKind.movie || MediaKind.show || MediaKind.episode || MediaKind.clip || MediaKind.unknown => level.admitsTitle(
    contentRating: item.contentRating,
    year: item.year,
    genres: item.genres ?? const [],
  ),
  MediaKind.season => reach == CapReach.opened || level == PlexRestrictionLevel.none,
  MediaKind.artist ||
  MediaKind.album ||
  MediaKind.track ||
  MediaKind.collection ||
  MediaKind.playlist ||
  MediaKind.photo ||
  MediaKind.folder => true,
};

LibraryPage<MediaItem> capPage(
  PlexRestrictionLevel level,
  List<MediaItem> items, {
  required int totalCount,
  required int offset,
  CapReach reach = CapReach.listed,
}) {
  final admitted = [
    for (final item in items)
      if (capAdmits(level, item, reach)) item,
  ];
  final refused = items.length - admitted.length;
  final total = refused == 0
      ? totalCount
      : admitted.isEmpty
      ? offset
      : totalCount - refused;
  return LibraryPage(items: admitted, totalCount: total, offset: offset);
}
