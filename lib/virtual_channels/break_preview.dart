/// A short break played on demand from the channel editor, so a grid
/// channel's breaks can be seen without waiting for the next :00 or :30.
///
/// The break is planned by the same playout engine the channel uses: clips
/// that fit, then the "Coming up" countdown, then the channel's next program
/// for a few seconds, after which the player closes on its own.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback, visibleForTesting;

import '../media/media_item.dart';
import 'channel_playback_controller.dart';
import 'channel_schedule.dart';
import 'lineup_resolver.dart' show scheduleEntryFor;
import 'virtual_channel.dart';

/// How long the preview's break lasts: the shortest clip that is at most
/// [maxClip] long plus [countdown], so one clip and then the countdown show;
/// just [countdown] (longer, to read it) without such a clip.
@visibleForTesting
Duration previewBreakLength(
  List<ScheduleEntry> clips, {
  Duration countdown = const Duration(seconds: 15),
  Duration maxClip = const Duration(minutes: 4),
}) {
  final fitting = [
    for (final c in clips)
      if (c.duration > Duration.zero && c.duration <= maxClip) c.duration,
  ];
  if (fitting.isEmpty) return countdown * 2;
  fitting.sort();
  return fitting.first + countdown;
}

/// The preview's programs from [now]: a break of [previewBreakLength] filled
/// from [clips] by the playout engine, then [next].
List<ScheduledProgram> planBreakPreview({
  required ScheduleEntry next,
  required List<ScheduleEntry> clips,
  required DateTime now,
}) {
  final length = previewBreakLength(clips);
  // Seeded by the time, so each preview shuffles the clips afresh.
  final playout = ChannelPlayout(
    channelId: 'break-preview:${now.millisecondsSinceEpoch}',
    lineup: Lineup([next]),
    filler: Lineup(clips),
  );
  final until = now.add(length).add(const Duration(seconds: 1));
  return [
    for (final (program, _) in playout.generate(PlayoutState(cursor: now, breakEnd: now.add(length)), until)) program,
  ];
}

/// Plays a planned break preview for [channel], then [next] for [programFor]
/// before closing the player.
class BreakPreviewController implements ChannelPlaybackController {
  BreakPreviewController._(
    this._channel,
    this._programs,
    this._items, {
    required this.keepDisplayMode,
    required this.programFor,
    this.startsAt,
    this.upNext,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The first thing to play: the preview's opening clip, or (without clips)
  /// the next program, held behind the countdown.
  static ChannelTuneTarget? start({
    required VirtualChannel channel,
    required MediaItem next,
    required List<MediaItem> clips,
    required bool keepDisplayMode,
    Duration programFor = const Duration(seconds: 8),
    DateTime Function()? now,
  }) {
    final clock = now ?? DateTime.now;
    final items = {
      for (final item in [...clips, next]) item.globalKey: item,
    };
    final programs = planBreakPreview(
      next: scheduleEntryFor(next),
      clips: [for (final c in clips) scheduleEntryFor(c)],
      now: clock(),
    );
    if (programs.isEmpty) return null;
    final seed = BreakPreviewController._(
      channel,
      programs,
      items,
      keepDisplayMode: keepDisplayMode,
      programFor: programFor,
      now: clock,
    );
    return seed._target(programs.first, Duration.zero);
  }

  final VirtualChannel _channel;
  final List<ScheduledProgram> _programs;
  final Map<String, MediaItem> _items;
  final DateTime Function() _now;

  /// How long the program after the break plays before the player closes.
  final Duration programFor;

  Timer? _closeTimer;

  @override
  final bool keepDisplayMode;

  @override
  final DateTime? startsAt;

  @override
  final ChannelPeek? upNext;

  // A preview plays its program whole (it closes after a few seconds).
  @override
  Duration? get cutAt => null;

  @override
  Future<ChannelTuneTarget?> skipBreak() async => _target(_show, _show.entryOffset);

  @override
  String get channelId => _channel.id;

  @override
  String get channelName => _channel.name;

  @override
  int get channelNumber => _channel.number;

  @override
  bool get countsTowardHistory => false;

  ScheduledProgram get _show => _programs.lastWhere((p) => !p.isFiller, orElse: () => _programs.last);

  ChannelTuneTarget? _target(ScheduledProgram program, Duration offset) {
    final item = _items[program.entry.key];
    if (item == null) return null;
    final show = _show;
    final controller = BreakPreviewController._(
      _channel,
      _programs,
      _items,
      keepDisplayMode: keepDisplayMode,
      programFor: programFor,
      now: _now,
      startsAt: program.start.isAfter(_now()) ? program.start : null,
      upNext: program.isFiller
          ? ChannelPeek(
              number: _channel.number,
              name: _channel.name,
              next: _items[show.entry.key],
              nextStart: show.start,
            )
          : null,
    );
    return ChannelTuneTarget(controller: controller, item: item, offset: offset);
  }

  @override
  void watching(MediaItem item, {VoidCallback? stop}) {
    // The program after the break is open (perhaps held behind the
    // countdown): let it play a moment from its start, then close.
    if (stop == null || _items[_show.entry.key]?.globalKey != item.globalKey) return;
    final untilStart = _show.start.difference(_now());
    _closeTimer?.cancel();
    _closeTimer = Timer((untilStart > Duration.zero ? untilStart : Duration.zero) + programFor, stop);
  }

  @override
  void stopped() {
    _closeTimer?.cancel();
    _closeTimer = null;
  }

  @override
  Future<ChannelTuneTarget?> afterProgram(MediaItem finished) async {
    final now = _now();
    for (final program in _programs) {
      if (!program.airsAt(now)) continue;
      if (_items[program.entry.key]?.globalKey != finished.globalKey) return _target(program, program.offsetAt(now));
      // It ended early: the next one from the top.
      final after = _programs.where((p) => !p.start.isBefore(program.end)).firstOrNull;
      return after == null ? null : _target(after, Duration.zero);
    }
    final upcoming = _programs.where((p) => p.start.isAfter(now)).firstOrNull;
    return upcoming == null ? null : _target(upcoming, Duration.zero);
  }

  // A preview stays on its own channel.
  @override
  Future<ChannelTuneTarget?> adjacent(int delta) async => null;

  @override
  ChannelPeek? peek(int delta) => null;

  @override
  void prepareNeighbors() {}
}
