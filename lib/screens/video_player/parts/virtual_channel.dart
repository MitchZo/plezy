part of '../../video_player_screen.dart';

extension _VideoPlayerVirtualChannelMethods on VideoPlayerScreenState {
  /// Whether this playback reports progress and scrobbles. A virtual channel
  /// never does (its credits prompt marks programs watched on request);
  /// everything else always does.
  bool get _reportsWatchHistory => widget.channel?.countsTowardHistory ?? true;

  /// Seek handler for a virtual channel's controls: the viewer cannot seek a
  /// broadcast, so requests are dropped.
  Future<void> _ignoreViewerSeek(Duration position) async {
    appLogger.d('Virtual channel: seek to $position ignored');
  }

  /// Resume a virtual channel after a pause the viewer did not choose (an
  /// audio interruption, the app in the background, a prompt): jump to where
  /// the broadcast is now, or to the program on air if this one has ended.
  Future<void> _catchUpVirtualChannel(Player currentPlayer) async {
    final pausedAt = _channelPausedAt;
    _channelPausedAt = null;
    if (pausedAt == null) return currentPlayer.play();
    final target = currentPlayer.state.position + DateTime.now().difference(pausedAt);
    final duration = currentPlayer.state.duration;
    if (duration > Duration.zero && target >= duration - const Duration(seconds: 5)) {
      await _tuneVirtualChannel(0);
      return;
    }
    await _performSeekPlayback(target);
    if (!mounted || player != currentPlayer) return;
    await currentPlayer.play();
  }

  /// Leave the current program of a virtual channel: for what the channel
  /// airs next ([delta] 0, when a program ends), or for the channel [delta]
  /// steps away (next/previous). The replacement opens in a new player
  /// screen at the right position, keeping the channel for later moves.
  Future<void> _tuneVirtualChannel(int delta) async {
    final controller = widget.channel;
    if (controller == null || !mounted || _shuttingDown || _episode.isLoadingNext) return;
    _setPlayerState(() {
      _episode.isLoadingNext = true;
    });

    ChannelTuneTarget? target;
    try {
      target = delta == 0 ? await controller.afterProgram(_currentMetadata) : await controller.adjacent(delta);
    } catch (e, st) {
      appLogger.w('Virtual channel: could not tune', error: e, stackTrace: st);
    }
    if (!mounted) return;
    if (target == null) {
      _clearEpisodeLoadingFlags();
      // Nothing airs soon after this program: leave the player. A failed
      // channel change keeps the current program playing.
      if (delta == 0) {
        unawaited(_handleBackButton());
      } else {
        showAppSnackBar(context, t.virtualChannels.noOtherChannel);
      }
      return;
    }

    try {
      await navigateToVideoPlayer(
        context,
        metadata: target.item,
        usePushReplacement: true,
        isOffline: _offlineLibraryMode,
        resolveWatchState: false,
        initialPosition: target.offset,
        explicitStartPolicy: true,
        channel: target.controller,
      );
    } finally {
      // No route commit (e.g. the launch was blocked): keep this screen usable.
      if (mounted) _clearEpisodeLoadingFlags();
    }
  }

  /// Move focus into the credits prompt when it is showing.
  bool _focusChannelCreditsPrompt() => _channelCreditsKey.currentState?.takeFocus() ?? false;

  /// The server the program on air comes from, or null when it is offline.
  MediaServerClient? _channelItemClient() => _getOnlineMediaServerClient(context);
}
