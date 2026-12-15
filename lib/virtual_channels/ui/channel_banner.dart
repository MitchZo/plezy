/// The banner a channel change shows the moment a channel button is pressed,
/// like a cable box: the channel's number and name, and what it airs when
/// that is already known, while the picture loads.
library;

import 'package:flutter/material.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../channel_playback_controller.dart';
import 'ztv_style.dart';

/// The Ztv info banner along the bottom of the picture for [peek].
class ChannelChangeBanner extends StatelessWidget {
  const ChannelChangeBanner({super.key, required this.peek});

  final ChannelPeek peek;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = DateTime.now();
    final onAir = peek.onAir;
    final (title, detail) = onAir == null ? (null, null) : _titleAndDetail(onAir);
    final start = peek.start;
    final end = peek.end;
    final double? progress = start == null || end == null || !end.isAfter(start)
        ? null
        : (now.difference(start).inSeconds / end.difference(start).inSeconds).clamp(0.0, 1.0).toDouble();
    final next = peek.next;
    final nextStart = peek.nextStart;

    return Positioned(
      left: 48,
      right: 48,
      bottom: 40,
      height: 124,
      child: IgnorePointer(
        child: Semantics(
          liveRegion: true,
          label: [vc.channelSemantic(number: peek.number, name: peek.name), ?title].join(', '),
          child: ExcludeSemantics(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xF51F31A0), Color(0xF50E1A5C)],
                ),
                border: Border.all(color: Ztv.badgeLine, width: 3),
                boxShadow: const [BoxShadow(color: Ztv.channelBottom, spreadRadius: 3)],
              ),
              child: DefaultTextStyle.merge(
                style: Ztv.text(18, color: Ztv.white),
                child: Row(
                  crossAxisAlignment: .stretch,
                  children: [
                    // The channel.
                    Container(
                      width: 170,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Ztv.headerTop, Ztv.headerBottom],
                        ),
                        border: Border(right: BorderSide(color: Ztv.headerLine, width: 3)),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Column(
                        mainAxisAlignment: .center,
                        children: [
                          Text(
                            '${peek.number}',
                            style: Ztv.text(
                              52,
                              weight: FontWeight.w800,
                              height: 1,
                              shadows: const [Shadow(color: Color(0xFF120A3A), offset: Offset(3, 3))],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            peek.name.toUpperCase(),
                            maxLines: 1,
                            overflow: .ellipsis,
                            style: Ztv.text(18, weight: FontWeight.w700, letterSpacing: 1),
                          ),
                        ],
                      ),
                    ),
                    // What is on.
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Column(
                          mainAxisAlignment: .center,
                          crossAxisAlignment: .stretch,
                          children: [
                            Text(
                              title ?? peek.name,
                              maxLines: 1,
                              overflow: .ellipsis,
                              style: Ztv.text(
                                30,
                                weight: FontWeight.w800,
                                color: Ztv.yellow,
                                shadows: Ztv.dropShadow,
                              ),
                            ),
                            if (detail != null)
                              Text(
                                detail,
                                maxLines: 1,
                                overflow: .ellipsis,
                                style: Ztv.text(20, weight: FontWeight.w500),
                              ),
                            if (progress != null) ...[
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: Container(
                                      height: 12,
                                      decoration: BoxDecoration(
                                        color: Ztv.navy,
                                        border: Border.all(color: Ztv.channelLine, width: 2),
                                      ),
                                      alignment: Alignment.centerLeft,
                                      child: FractionallySizedBox(
                                        widthFactor: progress,
                                        heightFactor: 1,
                                        child: const ColoredBox(color: Ztv.yellow),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  Text(
                                    '${ztvClock(start!, is24Hour: is24Hour)}-${ztvClock(end!, is24Hour: is24Hour)}',
                                    style: Ztv.text(18, color: Ztv.sky),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    // The time, and what is next.
                    Container(
                      width: 240,
                      decoration: const BoxDecoration(
                        border: Border(left: BorderSide(color: Ztv.cellLine, width: 3)),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        mainAxisAlignment: .center,
                        crossAxisAlignment: .start,
                        children: [
                          Text(ztvClock(now, is24Hour: is24Hour), style: Ztv.text(26, weight: FontWeight.w800)),
                          if (next != null) ...[
                            Text(
                              nextStart == null
                                  ? vc.listingNext.toUpperCase()
                                  : '${vc.listingNext.toUpperCase()} ${ztvClock(nextStart, is24Hour: is24Hour)}',
                              style: Ztv.text(17, color: Ztv.sky),
                            ),
                            Text(
                              _titleAndDetail(next).$1,
                              maxLines: 1,
                              overflow: .ellipsis,
                              style: Ztv.text(20, weight: FontWeight.w600),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The big title and the line under it: the show and "Episode · S4E11"
  /// for an episode, the title and year for anything else.
  static (String, String?) _titleAndDetail(MediaItem item) {
    final show = item.grandparentTitle?.trim();
    if (show != null && show.isNotEmpty) {
      final season = item.parentIndex;
      final episode = item.index;
      final code = season != null && episode != null ? 'S${season}E$episode' : null;
      final name = item.title?.trim();
      final detail = [if (name != null && name.isNotEmpty && name != show) '"$name"', ?code].join(' · ');
      return (show, detail.isEmpty ? null : detail);
    }
    return (item.displayTitle, item.year?.toString());
  }
}
