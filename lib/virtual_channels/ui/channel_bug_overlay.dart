/// A channel's bug in a corner of the picture while it plays: its own logo
/// from the channel hub, or Ztv's when it has none.
library;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:provider/provider.dart';

import '../channel_bugs.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'ztv_style.dart';

/// How tall a bug is drawn over the picture.
const bugHeight = 64.0;

/// How far a bug sits in from the edges: inside the part of the picture
/// every TV shows.
const _edgeX = 56.0;
const _edgeY = 40.0;

/// A bug's picture, drawn [height] tall (and at most 2.5 times as wide), in
/// [style]: flat white, or its own colours.
class BugImage extends StatelessWidget {
  const BugImage({super.key, required this.picture, required this.style, this.height = bugHeight});

  final BugPicture picture;
  final BugStyle style;
  final double height;

  @override
  Widget build(BuildContext context) {
    final white = style == BugStyle.white;
    final Widget image = picture.svg
        ? SvgPicture.memory(
            picture.bytes,
            height: height,
            fit: BoxFit.contain,
            colorFilter: white ? const ColorFilter.mode(Colors.white, BlendMode.srcIn) : null,
          )
        : Image.memory(
            picture.bytes,
            height: height,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
            color: white ? Colors.white : null,
            colorBlendMode: white ? BlendMode.srcIn : null,
            errorBuilder: (_, _, _) => SizedBox(height: height),
          );
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: height * 2.5, maxHeight: height),
      child: image,
    );
  }
}

/// The bug over a channel's picture. Put it straight in the player's stack.
class ChannelBugOverlay extends StatelessWidget {
  const ChannelBugOverlay({super.key, required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context) {
    final bug = context.select<VirtualChannelsProvider, ChannelBug?>((p) => p.channelById(channelId)?.bug);
    if (bug == null) return const ZtvBug();
    return _HubBug(key: ValueKey(bug.file), bug: bug);
  }
}

class _HubBug extends StatefulWidget {
  const _HubBug({super.key, required this.bug});

  final ChannelBug bug;

  @override
  State<_HubBug> createState() => _HubBugState();
}

class _HubBugState extends State<_HubBug> {
  BugPicture? _picture;

  /// It could not be loaded from anywhere: Ztv's own bug stands in.
  bool _missing = false;

  @override
  void initState() {
    super.initState();
    final file = widget.bug.file;
    context.read<VirtualChannelsProvider>().bugs.load(file).then((picture) {
      if (!mounted) return;
      setState(() {
        _picture = picture;
        _missing = picture == null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_missing) return const ZtvBug();
    final picture = _picture;
    final corner = widget.bug.corner;
    final top = corner == BugCorner.topLeft || corner == BugCorner.topRight;
    final left = corner == BugCorner.topLeft || corner == BugCorner.bottomLeft;
    return Positioned(
      top: top ? _edgeY : null,
      bottom: top ? null : _edgeY,
      left: left ? _edgeX : null,
      right: left ? null : _edgeX,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: picture == null
              // Still loading: nothing, rather than Ztv's bug for a moment.
              ? const SizedBox.shrink()
              : Opacity(
                  opacity: widget.bug.style == BugStyle.white ? 0.5 : 0.85,
                  child: BugImage(picture: picture, style: widget.bug.style),
                ),
        ),
      ),
    );
  }
}
