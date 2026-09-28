import 'package:collection/collection.dart';

import '../media/media_hub.dart';
import '../media/ids.dart';
import '../media/media_library.dart';
import '../media/merged_item.dart';
import 'external_ids.dart';
import 'global_key_utils.dart';

List<MediaHub> mergeHubRows(
  List<MediaHub> hubs, {
  required Set<String> reachableServerIds,
  Map<String, ExternalIds> externalIds = const {},
}) {
  final byIdentifier = groupBy(hubs, (hub) => hub.identifier ?? hub.id).values;
  final byTitle = groupBy(byIdentifier, (members) => _titleKey(members.first)).values;
  return [for (final groups in byTitle) _mergeRow(groups.flattened.toList(), reachableServerIds, externalIds)];
}

final RegExp _whitespace = RegExp(r'\s+');

String _titleKey(MediaHub hub) => '${hub.type}\u0000${hub.title.trim().replaceAll(_whitespace, ' ').toLowerCase()}';

MediaHub _mergeRow(List<MediaHub> members, Set<String> reachableServerIds, Map<String, ExternalIds> externalIds) {
  final copies = [
    for (final hub in members)
      for (final item in hub.items)
        if (_isReachable(item.serverId ?? hub.serverId, reachableServerIds)) MediaCopy(item, reachable: true),
  ];
  final titles = mergeCopies(copies, externalIds: externalIds);
  if (members.length > 1) {
    mergeSort(titles, compare: (a, b) => _newestAddedAt(b).compareTo(_newestAddedAt(a)));
  }
  final items = [for (final title in titles) title.displayItem];
  return members.first.copyWith(items: items, size: items.length);
}

bool _isReachable(String? serverId, Set<String> reachableServerIds) =>
    serverId == null || reachableServerIds.contains(serverId);

int _newestAddedAt(MergedItem title) => title.copies.map((copy) => copy.item.addedAt ?? 0).max;

/// Sorts home hubs by the user's library order. Hubs without a known library
/// stay after known-library hubs, preserving their relative server order.
bool sortMediaHubsByLibraryOrder(List<MediaHub> hubs, List<MediaLibrary> libraryOrder) {
  if (hubs.length < 2 || libraryOrder.isEmpty) return false;

  final orderByGlobalKey = <String, int>{};
  for (var i = 0; i < libraryOrder.length; i++) {
    orderByGlobalKey.putIfAbsent(libraryOrder[i].globalKey, () => i);
  }

  final indexedHubs = [for (var i = 0; i < hubs.length; i++) (index: i, hub: hubs[i])];
  indexedHubs.sort((a, b) {
    final aIndex = _hubLibraryOrderIndex(a.hub, orderByGlobalKey);
    final bIndex = _hubLibraryOrderIndex(b.hub, orderByGlobalKey);
    if (aIndex == null && bIndex == null) return a.index.compareTo(b.index);
    if (aIndex == null) return 1;
    if (bIndex == null) return -1;

    final order = aIndex.compareTo(bIndex);
    if (order != 0) return order;
    return a.index.compareTo(b.index);
  });

  var changed = false;
  for (var i = 0; i < hubs.length; i++) {
    final hub = indexedHubs[i].hub;
    if (!identical(hubs[i], hub)) changed = true;
    hubs[i] = hub;
  }
  return changed;
}

int? _hubLibraryOrderIndex(MediaHub hub, Map<String, int> orderByGlobalKey) {
  final hubLibraryKey = _globalKey(serverIdOrNull(hub.serverId), hub.libraryId);
  final hubIndex = hubLibraryKey == null ? null : orderByGlobalKey[hubLibraryKey];
  if (hubIndex != null) return hubIndex;

  int? bestIndex;
  for (final item in hub.items) {
    final key = _globalKey(serverIdOrNull(item.serverId ?? hub.serverId), item.libraryId);
    final index = key == null ? null : orderByGlobalKey[key];
    if (index != null && (bestIndex == null || index < bestIndex)) {
      bestIndex = index;
    }
  }
  return bestIndex;
}

String? _globalKey(ServerId? serverId, String? libraryId) {
  if (serverId == null || libraryId == null) return null;
  return buildGlobalKey(ServerId(serverId), libraryId);
}
