/// "Add to channel…" on a show's or movie's menu: put the title on one of the
/// channels that can play it, or start a new channel with it.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../virtual_channel.dart';
import '../virtual_channel_store.dart';
import '../virtual_channels_provider.dart';

/// Whether [item] can be put on a channel: a show or a movie on a server.
bool canAddToChannel(MediaItem item) =>
    item.serverId != null && (item.kind == MediaKind.show || item.kind == MediaKind.movie);

/// The channels [item] can join: show channels for a show (a one-show
/// channel becomes a channel of shows), picked-movie and movie-filter
/// channels for a movie.
List<VirtualChannel> channelsFor(MediaItem item, List<VirtualChannel> channels) => [
  for (final channel in channels)
    if (item.kind == MediaKind.movie
        ? channel.effectiveKind == ChannelKind.pickedMovies || channel.effectiveKind == ChannelKind.movieFilters
        : channel.effectiveKind == ChannelKind.shows || channel.effectiveKind == ChannelKind.oneShow)
      channel,
];

/// The source that plays [item] on a channel.
PoolSource sourceFor(MediaItem item) {
  final serverId = item.serverId!;
  if (item.kind == MediaKind.movie) {
    final year = item.year == null ? '' : ' (${item.year})';
    return MovieSource(serverId: serverId, movieId: item.id, title: '${item.displayTitle}$year');
  }
  return ShowSource(serverId: serverId, showId: item.id, title: item.displayTitle);
}

bool _sameSource(PoolSource a, PoolSource b) => switch ((a, b)) {
  (final MovieSource x, final MovieSource y) => x.serverId == y.serverId && x.movieId == y.movieId,
  (final ShowSource x, final ShowSource y) => x.serverId == y.serverId && x.showId == y.showId,
  _ => false,
};

/// [channel] with [item] added (a one-show channel becomes a channel of
/// shows), or null when it is already on it.
VirtualChannel? withTitle(VirtualChannel channel, MediaItem item) {
  final source = sourceFor(item);
  if (channel.lineup.sources.any((s) => _sameSource(s, source))) return null;
  final kind = channel.effectiveKind == ChannelKind.oneShow ? ChannelKind.shows : channel.effectiveKind;
  return channel.copyWith(
    kind: kind,
    lineup: ContentPool(sources: [...channel.lineup.sources, source], order: channel.lineup.order),
  );
}

/// A new channel playing only [item], numbered after the others.
VirtualChannel channelOf(MediaItem item, List<VirtualChannel> channels) {
  final movie = item.kind == MediaKind.movie;
  return VirtualChannel(
    id: const Uuid().v4(),
    number: nextFreeChannelNumber(channels),
    name: item.displayTitle,
    kind: movie ? ChannelKind.pickedMovies : ChannelKind.oneShow,
    lineup: ContentPool(sources: [sourceFor(item)], order: movie ? PoolOrder.shuffle : PoolOrder.inOrder),
  );
}

Future<void> addToChannel(BuildContext context, MediaItem item) async {
  if (!canAddToChannel(item)) return;
  final vc = t.virtualChannels;
  final provider = context.read<VirtualChannelsProvider>();
  final channels = channelsFor(item, provider.channels);
  final choice = await showOptionPickerDialog<String>(
    context,
    title: vc.addToChannelTitle(title: item.displayTitle),
    options: [
      (icon: Symbols.add_rounded, label: vc.newChannelWith(title: item.displayTitle), value: ''),
      for (final channel in channels)
        (icon: Symbols.live_tv_rounded, label: '${channel.number}  ${channel.name}', value: channel.id),
    ],
  );
  if (choice == null || !context.mounted) return;
  if (choice.isEmpty) {
    final channel = channelOf(item, provider.channels);
    await provider.save(channel);
    if (context.mounted) showSuccessSnackBar(context, vc.channelMade(number: channel.number, name: channel.name));
    return;
  }
  final channel = channels.firstWhere((c) => c.id == choice);
  final updated = withTitle(channel, item);
  if (updated == null) {
    showSuccessSnackBar(context, vc.alreadyOnChannel(channel: channel.name));
    return;
  }
  await provider.save(updated);
  if (context.mounted) showSuccessSnackBar(context, vc.addedToChannel(channel: channel.name));
}
