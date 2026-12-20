/// Opening a virtual channel in the video player.
library;

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../models/transcode_quality_preset.dart';
import '../utils/video_player_navigation.dart';
import 'virtual_channel.dart';
import 'virtual_channels_provider.dart';

/// Tune to [channel]: open what it airs now, at the right position, in a
/// player that follows the channel from then on. Returns false when nothing
/// airs now or soon (the caller shows why); otherwise completes when the
/// player closes.
Future<bool> tuneToChannel(BuildContext context, VirtualChannel channel, {bool onlyIfCurrent = false}) async {
  final target = await context.read<VirtualChannelsProvider>().tune(channel);
  if (target == null || !context.mounted) return false;
  if (onlyIfCurrent && ModalRoute.of(context)?.isCurrent == false) return false;
  await navigateToVideoPlayer(
    context,
    metadata: target.item,
    resolveWatchState: false,
    initialPosition: target.offset,
    explicitStartPolicy: true,
    channel: target.controller,
    selectedMediaIndex: target.mediaIndex,
    selectedMediaSourceId: target.mediaSourceId,
    selectedQualityPreset: target.playOriginal ? TranscodeQualityPreset.original : null,
  );
  return true;
}
