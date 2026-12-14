import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../i18n/strings.g.dart';
import '../../utils/snackbar_helper.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// Let the viewer choose one collection or video playlist from every server,
/// with [current] marked. Returns null when there are none or the viewer
/// backs out. Listing can take a moment on large servers; [onLoading] is
/// told when it starts and ends so the caller can show it.
Future<CollectionSource?> chooseCollection(
  BuildContext context, {
  CollectionSource? current,
  ValueChanged<bool>? onLoading,
}) async {
  final provider = context.read<VirtualChannelsProvider>();
  final List<({CollectionSource source, String server})> collections;
  onLoading?.call(true);
  try {
    collections = await provider.allCollections();
  } finally {
    onLoading?.call(false);
  }
  if (!context.mounted) return null;
  if (collections.isEmpty) {
    showErrorSnackBar(context, t.virtualChannels.noCollections);
    return null;
  }
  final servers = {for (final c in collections) c.server};
  String key(CollectionSource c) => '${c.serverId}|${c.isPlaylist}|${c.itemId}';
  final chosen = await showChoiceDialog<String>(
    context,
    title: t.virtualChannels.collectionOrPlaylist,
    options: [
      for (final c in collections)
        (
          key(c.source),
          [
            c.source.title,
            if (c.source.isPlaylist) t.virtualChannels.playlistTag,
            if (servers.length > 1) c.server,
          ].join(' · '),
        ),
    ],
    selected: {if (current != null) key(current)},
  );
  if (chosen == null || chosen.isEmpty) return null;
  return collections.firstWhere((c) => key(c.source) == chosen.first).source;
}
