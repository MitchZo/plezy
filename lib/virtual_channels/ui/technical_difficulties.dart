/// The "Technical difficulties, please stand by" card a channel shows when
/// its program can't be played, in place of an error message: like a real
/// station, it keeps trying on its own, and the remote still changes channel.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../focus/dpad_navigator.dart';
import '../../i18n/strings.g.dart';
import '../channel_playback_controller.dart' show ChannelPeek;
import 'channel_banner.dart';

class TechnicalDifficulties extends StatefulWidget {
  const TechnicalDifficulties({
    super.key,
    required this.onRetry,
    required this.onChannelUp,
    required this.onChannelDown,
    this.focusNode,
    this.banner,
    this.retryEvery = const Duration(seconds: 30),
  });

  /// Tune the channel in again (Select, and every [retryEvery]).
  final VoidCallback onRetry;
  final VoidCallback onChannelUp;
  final VoidCallback onChannelDown;
  final FocusNode? focusNode;

  /// The channel banner, while a channel change is under way.
  final ChannelPeek? banner;

  final Duration retryEvery;

  /// The card itself, 4:3 like the broadcast it stands in for.
  static const asset = 'assets/ztv_technical_difficulties.png';

  @override
  State<TechnicalDifficulties> createState() => _TechnicalDifficultiesState();
}

class _TechnicalDifficultiesState extends State<TechnicalDifficulties> {
  Timer? _retry;

  @override
  void initState() {
    super.initState();
    _retry = Timer.periodic(widget.retryEvery, (_) => widget.onRetry());
  }

  @override
  void dispose() {
    _retry?.cancel();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (!event.isActionable) {
      // Let a held key's release through only for keys this card uses.
      return event.logicalKey.isSelectKey ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.mediaFastForward) {
      widget.onChannelUp();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.mediaRewind) {
      widget.onChannelDown();
      return KeyEventResult.handled;
    }
    if (key.isSelectKey) {
      if (event is KeyDownEvent) widget.onRetry();
      return KeyEventResult.handled;
    }
    // Back and the rest go on to the player (Back leaves it).
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: widget.focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Semantics(
        label: t.virtualChannels.technicalDifficulties,
        child: ColoredBox(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Pillarboxed, as a 4:3 card on a wide screen was.
              Image.asset(TechnicalDifficulties.asset, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
              if (widget.banner case final banner?) ChannelChangeBanner(peek: banner),
            ],
          ),
        ),
      ),
    );
  }
}
