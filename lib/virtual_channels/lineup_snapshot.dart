/// Lineups as they are kept and shared: each item without the details only
/// its own screens need.
library;

import '../media/media_item.dart';

/// Details a channel never shows or schedules by, and that make up most of
/// an item's size: the server's whole response, cast and crew, scores, and
/// extra artwork. Playback fetches the item afresh, so it never misses them.
const _leftOut = {
  'raw',
  'roles',
  'directors',
  'writers',
  'producers',
  'countries',
  'styles',
  'moods',
  'ratings',
  'backdropPaths',
  'grandparentBackdropPaths',
};

/// [item] as JSON, without [_leftOut]; [MediaItem.fromJson] reads it back.
Map<String, Object?> compactItemJson(MediaItem item) => {
  for (final MapEntry(:key, :value) in item.toJson().entries)
    if (!_leftOut.contains(key)) key: value,
};
