/// The contract between the video player and a virtual channel.
library;

import 'package:flutter/foundation.dart' show VoidCallback;

import '../media/media_item.dart';

/// What the player should open for a channel: an item and where to start.
class ChannelTuneTarget {
  const ChannelTuneTarget({
    required this.controller,
    required this.item,
    required this.offset,
    this.mediaIndex,
    this.mediaSourceId,
    this.playOriginal = false,
  });

  /// The channel this target belongs to; the player keeps it for the next
  /// program and channel changes.
  final ChannelPlaybackController controller;

  final MediaItem item;

  /// Where to start inside [item].
  final Duration offset;

  /// The version of [item] to play (its index, and for servers that name
  /// versions, its id), when the channel picked one; null leaves it to the
  /// player's usual choice.
  final int? mediaIndex;
  final String? mediaSourceId;

  /// Play the file as it is rather than at the player's default quality, so
  /// the server does not have to convert it (quick channel changes).
  final bool playOriginal;
}

/// A channel as shown the moment the viewer presses a channel button, before
/// it has been tuned: its number and name, and what it airs now when that is
/// already known.
class ChannelPeek {
  const ChannelPeek({
    required this.number,
    required this.name,
    this.onAir,
    this.start,
    this.end,
    this.next,
    this.nextStart,
  });

  final int number;
  final String name;
  final MediaItem? onAir;

  /// When [onAir] started and ends, when known.
  final DateTime? start;
  final DateTime? end;

  /// What airs after it, and when, when known.
  final MediaItem? next;
  final DateTime? nextStart;
}

/// Lets the video player act as a channel: when a program ends it moves on to
/// what the channel airs next, and next/previous change channel.
abstract interface class ChannelPlaybackController {
  /// The channel's id, as the channel list knows it.
  String get channelId;

  String get channelName;

  int get channelNumber;

  /// Whether watching reports progress to the server and scrobbles.
  bool get countsTowardHistory;

  /// [item] is on: the other TVs in the house can see it (through the
  /// channel hub) and take it over. [stop] closes this player when one does.
  void watching(MediaItem item, {VoidCallback? stop});

  /// The player closed.
  void stopped();

  /// Whether the TV keeps its current display mode while on channels instead
  /// of switching to match each program (Apple TV Match Content), so channel
  /// changes are not held up by the TV's switch.
  bool get keepDisplayMode;

  /// When the program this controller was tuned to begins, if that was still
  /// ahead at the time (the channel was off air until then); null when it
  /// was already on. The player waits for it rather than starting early, so
  /// what plays matches the guide.
  DateTime? get startsAt;

  /// While a break clip plays: the channel's next program and its start
  /// ([ChannelPeek.next], [ChannelPeek.nextStart]), for the "Up next" strip.
  /// Null for the channel's own programs.
  ChannelPeek? get upNext;

  /// Where in the item this program stops for a commercial break, when it
  /// stops before the item's end (an episode aired in parts); null when it
  /// plays to the end. The player moves on ([afterProgram]) on reaching it.
  Duration? get cutAt;

  /// A break clip could not play: the program the break leads to, held
  /// behind the "Coming up" countdown until its start (or joined partway in
  /// when it has started). Null when nothing follows.
  Future<ChannelTuneTarget?> skipBreak();

  /// What to play after [finished] ended: the program on air now, joined
  /// partway in, or, when [finished] is still scheduled (it ended early, e.g.
  /// after a seek), the program after it from the start. Null when nothing
  /// airs soon.
  Future<ChannelTuneTarget?> afterProgram(MediaItem finished);

  /// The channel [delta] steps away in the channel list (each step one
  /// channel up or down), tuned to what it airs now. Channels with nothing on
  /// air are skipped; null when none has.
  Future<ChannelTuneTarget?> adjacent(int delta);

  /// The channel [adjacent] would most likely land on, without waiting: for
  /// the banner shown as soon as a channel button is pressed. Null when there
  /// is no other channel.
  ChannelPeek? peek(int delta);

  /// Work out in the background what the channels either side of this one
  /// air, so changing to them starts sooner. Starts no streams.
  void prepareNeighbors();
}
