/// What the player shows while a channel is off air until its next program:
/// the program, when it starts and a countdown, over a dark screen, like a
/// station's "coming up" slate.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_server_client.dart';
import '../../utils/formatters.dart';
import '../../widgets/optimized_media_image.dart';
import '../channel_playback_controller.dart';
import '../program_title.dart';

/// Fills the player while the channel waits for [startsAt]; [peek] is the
/// channel and its next program, [client] serves the poster.
class ComingUpCard extends StatefulWidget {
  const ComingUpCard({super.key, required this.peek, required this.startsAt, this.client, this.now = DateTime.now});

  final ChannelPeek peek;
  final DateTime startsAt;
  final MediaServerClient? client;
  final DateTime Function() now;

  @override
  State<ComingUpCard> createState() => _ComingUpCardState();
}

class _ComingUpCardState extends State<ComingUpCard> {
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
    final theme = Theme.of(context);
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final muted = Colors.white.withValues(alpha: 0.7);
    final peek = widget.peek;
    final onAir = peek.onAir;
    final title = onAir == null ? null : programTitle(onAir);
    final left = widget.startsAt.difference(widget.now());
    final countdown = left.inSeconds <= 0
        ? t.virtualChannels.startingNow
        : t.virtualChannels.startsIn(time: countdownLabel(left));
    final heading = t.virtualChannels.comingUpAt(time: formatClockTime(widget.startsAt.toLocal(), is24Hour: is24Hour));
    return Positioned.fill(
      child: IgnorePointer(
        child: ColoredBox(
          color: const Color(0xFF0E0F12),
          child: Semantics(
            label: [
              t.virtualChannels.channelSemantic(number: peek.number, name: peek.name),
              heading,
              ?title,
            ].join(', '),
            child: ExcludeSemantics(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(48),
                  child: Row(
                    mainAxisSize: .min,
                    children: [
                      if (onAir != null) ...[
                        ClipRRect(
                          borderRadius: const BorderRadius.all(Radius.circular(12)),
                          child: OptimizedMediaImage.poster(
                            client: widget.client,
                            imagePath: onAir.posterThumb(),
                            width: 200,
                            height: 300,
                            fallbackIcon: Symbols.live_tv_rounded,
                          ),
                        ),
                        const SizedBox(width: 48),
                      ],
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: Column(
                            mainAxisSize: .min,
                            crossAxisAlignment: .start,
                            children: [
                              Text(
                                '${peek.number}  ${peek.name}',
                                maxLines: 1,
                                overflow: .ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(color: muted),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                heading,
                                style: theme.textTheme.headlineSmall?.copyWith(
                                  color: Colors.white,
                                  fontWeight: .w700,
                                ),
                              ),
                              if (title != null) ...[
                                const SizedBox(height: 8),
                                Text(
                                  title,
                                  maxLines: 3,
                                  overflow: .ellipsis,
                                  style: theme.textTheme.displaySmall?.copyWith(
                                    color: Colors.white,
                                    fontWeight: .w800,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 24),
                              Text(countdown, style: theme.textTheme.titleLarge?.copyWith(color: muted)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [left] as a countdown: "6:42", or "1:02:05" past an hour; never below
/// "0:01" while time is left.
String countdownLabel(Duration left) {
  final seconds = left.inMilliseconds <= 0 ? 0 : (left.inMilliseconds + 999) ~/ 1000;
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}
