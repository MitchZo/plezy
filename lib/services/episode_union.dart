import 'package:collection/collection.dart';

import '../media/merged_item.dart';

List<MergedItem> unionChildren(List<MediaCopy> copies) {
  final groups = <List<MediaCopy>>[];
  for (final copy in copies) {
    final group = groups.firstWhereOrNull((members) => sameLeaf(members.first.item, copy.item));
    if (group != null) {
      group.add(copy);
    } else {
      groups.add([copy]);
    }
  }
  final merged = [for (final members in groups) MergedItem(members.first, others: members.sublist(1))];
  const unnumbered = 1 << 30;
  int season(MergedItem title) => title.preferred.item.parentIndex ?? unnumbered;
  int number(MergedItem title) => title.preferred.item.index ?? unnumbered;
  mergeSort(
    merged,
    compare: (a, b) {
      final bySeason = season(a).compareTo(season(b));
      return bySeason != 0 ? bySeason : number(a).compareTo(number(b));
    },
  );
  return merged;
}
