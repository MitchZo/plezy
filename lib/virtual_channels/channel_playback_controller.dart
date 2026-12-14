/// The contract between the video player and a virtual channel.
library;

import '../media/media_item.dart';

/// What the player should open for a channel: an item and where to start.
class ChannelTuneTarget {
  const ChannelTuneTarget({required this.controller, required this.item, required this.offset});

  /// The channel this target belongs to; the player keeps it for the next
  /// program and channel changes.
  final ChannelPlaybackController controller;

  final MediaItem item;

  /// Where to start inside [item].
  final Duration offset;
}

/// Lets the video player act as a channel: when a program ends it moves on to
/// what the channel airs next, and next/previous change channel.
abstract interface class ChannelPlaybackController {
  String get channelName;

  int get channelNumber;

  /// Whether watching reports progress to the server and scrobbles.
  bool get countsTowardHistory;

  /// What to play after [finished] ended: the program on air now, joined
  /// partway in, or, when [finished] is still scheduled (it ended early, e.g.
  /// after a seek), the program after it from the start. Null when nothing
  /// airs soon.
  Future<ChannelTuneTarget?> afterProgram(MediaItem finished);

  /// The channel [delta] steps away in the channel list, tuned to what it
  /// airs now. Channels with nothing on air are skipped; null when none has.
  Future<ChannelTuneTarget?> adjacent(int delta);
}
