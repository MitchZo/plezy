/// The strip over the picture while a break clip plays: the Ztv badge, what
/// the channel airs next and a countdown to it, like a station's lower third.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../i18n/strings.g.dart';
import '../channel_playback_controller.dart';
import '../program_title.dart';
import 'coming_up_card.dart' show countdownLabel;
import 'ztv_style.dart';

/// Shows [upNext] (its [ChannelPeek.next] at [ChannelPeek.nextStart]).
class BreakStrip extends StatefulWidget {
  const BreakStrip({super.key, required this.upNext, this.now = DateTime.now});

  final ChannelPeek upNext;
  final DateTime Function() now;

  @override
  State<BreakStrip> createState() => _BreakStripState();
}

class _BreakStripState extends State<BreakStrip> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final next = widget.upNext.next;
    final start = widget.upNext.nextStart;
    final title = next == null ? null : programTitle(next);
    final heading = start == null ? vc.upNext : vc.upNextAt(time: ztvClock(start, is24Hour: is24Hour));
    final left = start?.difference(widget.now());
    return Positioned(
      left: 48,
      bottom: 40,
      child: IgnorePointer(
        child: Semantics(
          label: [heading, ?title].join(', '),
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ZtvBox(
                tone: ZtvTone.header,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                child: Row(
                  mainAxisSize: .min,
                  children: [
                    const ZtvBadge(size: 26),
                    const SizedBox(width: 18),
                    Flexible(
                      child: Column(
                        mainAxisSize: .min,
                        crossAxisAlignment: .start,
                        children: [
                          Text(
                            heading.toUpperCase(),
                            style: Ztv.text(18, weight: FontWeight.w700, color: Ztv.sky, letterSpacing: 1),
                          ),
                          if (title != null)
                            Text(
                              title,
                              maxLines: 1,
                              overflow: .ellipsis,
                              style: Ztv.text(28, weight: FontWeight.w800, color: Ztv.yellow, shadows: Ztv.dropShadow),
                            ),
                        ],
                      ),
                    ),
                    if (left != null && left > Duration.zero) ...[
                      const SizedBox(width: 24),
                      Text(
                        countdownLabel(left),
                        style: Ztv.text(30, weight: FontWeight.w800, color: Ztv.white),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
