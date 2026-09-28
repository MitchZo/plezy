import 'package:collection/collection.dart';

import '../media/merged_item.dart';

List<MediaCopy> orderPlaybackCopies(List<MediaCopy> copies, {required Set<String> ownedServerIds}) {
  bool owned(MediaCopy copy) => ownedServerIds.contains(copy.serverId);
  final reachable = [
    for (final copy in copies)
      if (copy.reachable) copy,
  ];
  mergeSort(
    reachable,
    compare: (a, b) {
      if (owned(a) != owned(b)) return owned(a) ? -1 : 1;
      return (b.progressMs ?? 0).compareTo(a.progressMs ?? 0);
    },
  );
  return reachable;
}
