/// The banner a channel change shows the moment a channel button is pressed,
/// like a cable box: the channel's number and name, and what it airs when
/// that is already known, while the picture loads.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../i18n/strings.g.dart';
import '../../media/media_server_client.dart';
import '../../widgets/optimized_media_image.dart';
import '../channel_playback_controller.dart';
import '../program_title.dart';

/// Top-left card over the player for [peek]; [client] serves the program's
/// poster.
class ChannelChangeBanner extends StatelessWidget {
  const ChannelChangeBanner({super.key, required this.peek, this.client});

  final ChannelPeek peek;
  final MediaServerClient? client;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = Colors.white.withValues(alpha: 0.7);
    final onAir = peek.onAir;
    final title = onAir == null ? null : programTitle(onAir);
    return Positioned(
      left: 32,
      top: 32,
      child: IgnorePointer(
        child: Semantics(
          liveRegion: true,
          label: [t.virtualChannels.channelSemantic(number: peek.number, name: peek.name), ?title].join(', '),
          child: ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 520),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xF21B1C20),
                borderRadius: const BorderRadius.all(Radius.circular(18)),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              child: Row(
                mainAxisSize: .min,
                children: [
                  if (onAir != null) ...[
                    ClipRRect(
                      borderRadius: const BorderRadius.all(Radius.circular(8)),
                      child: OptimizedMediaImage.poster(
                        client: client,
                        imagePath: onAir.posterThumb(),
                        width: 60,
                        height: 90,
                        fallbackIcon: Symbols.live_tv_rounded,
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],
                  Flexible(
                    child: Column(
                      mainAxisSize: .min,
                      crossAxisAlignment: .start,
                      children: [
                        Row(
                          mainAxisSize: .min,
                          crossAxisAlignment: .baseline,
                          textBaseline: .alphabetic,
                          children: [
                            Text(
                              '${peek.number}',
                              style: theme.textTheme.headlineMedium?.copyWith(
                                color: Colors.white,
                                fontWeight: .w800,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                peek.name,
                                maxLines: 1,
                                overflow: .ellipsis,
                                style: theme.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: .w600),
                              ),
                            ),
                          ],
                        ),
                        if (title != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            title,
                            maxLines: 2,
                            overflow: .ellipsis,
                            style: theme.textTheme.bodyLarge?.copyWith(color: muted),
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
    );
  }
}
