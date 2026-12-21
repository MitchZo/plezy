part of '../../video_player_screen.dart';

extension _VideoPlayerVirtualChannelMethods on VideoPlayerScreenState {
  /// Whether this playback reports progress and scrobbles. A virtual channel
  /// never does (its credits prompt marks programs watched on request);
  /// everything else always does.
  bool get _reportsWatchHistory => _channel?.countsTowardHistory ?? true;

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
    final cut = _channel?.cutAt;
    if ((duration > Duration.zero && target >= duration - const Duration(seconds: 5)) ||
        (cut != null && target >= cut)) {
      await _tuneVirtualChannel(0);
      return;
    }
    await _performSeekPlayback(target);
    if (!mounted || player != currentPlayer) return;
    await currentPlayer.play();
  }

  /// The channel program reached its cut ([ChannelPlaybackController.cutAt]):
  /// a commercial break interrupts the episode, so move on as if it ended.
  void _checkChannelCut(Duration position) {
    final cut = _channel?.cutAt;
    if (cut == null || position < cut || _channelChanging || _channelComingUp != null || _shuttingDown) return;
    if (_episode.completionLatch.triggered) return;
    _episode.completionLatch.latch();
    unawaited(_tuneVirtualChannel(0));
  }

  /// Leave the current program of a virtual channel: for what the channel
  /// airs next ([delta] 0, when a program ends), or for the channel [delta]
  /// steps away (next/previous). The banner shows the destination at once.
  /// Presses during a change add up and are acted on when it is done, and a
  /// channel passed by on the way is never played.
  Future<void> _tuneVirtualChannel(int delta) async {
    final controller = _channel;
    if (controller == null || !mounted || _shuttingDown) return;
    if (delta != 0) {
      _pendingChannelDelta += delta;
      _showChannelBanner(controller.peek(_pendingChannelDelta));
    }
    // A change under way moves on from this program anyway.
    if (_channelChanging) return;
    _channelChanging = true;
    var programEnded = delta == 0;
    try {
      while (mounted && !_shuttingDown) {
        final current = _channel;
        if (current == null) break;
        final int move;
        if (_pendingChannelDelta != 0) {
          move = _pendingChannelDelta;
          _pendingChannelDelta = 0;
        } else if (programEnded) {
          move = 0;
        } else {
          break;
        }
        programEnded = false;
        if (!await _changeChannelProgram(current, move)) break;
      }
    } finally {
      _channelChanging = false;
      if (mounted) _clearEpisodeLoadingFlags();
    }
  }

  /// One step of [_tuneVirtualChannel]: find what to play for [move] and
  /// play it. False when this player is done (it is closing, or handed over
  /// to a new one).
  Future<bool> _changeChannelProgram(ChannelPlaybackController controller, int move) async {
    _setPlayerState(() {
      _episode.isLoadingNext = true;
    });
    final timing = _channelTiming = ChannelStartTiming(move == 0 ? 'next program' : 'channel change');

    ChannelTuneTarget? target;
    try {
      target = move == 0 ? await controller.afterProgram(_currentMetadata) : await controller.adjacent(move);
    } catch (e, st) {
      appLogger.w('Virtual channel: could not tune', error: e, stackTrace: st);
    }
    if (!mounted || _shuttingDown) return false;
    if (target == null) {
      _clearEpisodeLoadingFlags();
      // Nothing airs soon after this program: leave the player. A failed
      // channel change keeps the current program playing.
      if (move == 0) {
        unawaited(_handleBackButton());
        return false;
      }
      _hideChannelBanner();
      showAppSnackBar(context, t.virtualChannels.noOtherChannel);
      return true;
    }

    timing
      ..label = '${target.controller.channelNumber} ${target.controller.channelName} (${timing.label})'
      ..mark('schedule');
    if (move != 0) {
      if (_pendingChannelDelta != 0) {
        // More presses came in while this channel was found: pass it by
        // without starting its stream, and go on from it.
        _channelOverride = target.controller;
        _showChannelBanner(target.controller.peek(_pendingChannelDelta));
        return true;
      }
      _showChannelBanner(_peekOf(target));
    }
    return _playChannelTarget(target);
  }

  /// Load [target] into this player, keeping it (and its video surface)
  /// rather than building a new one: much quicker. A transcode of the
  /// program being left is ended first, so a server that allows one stream
  /// at a time has room for the new one. If the player cannot take the new
  /// program, a new player opens it instead.
  Future<bool> _playChannelTarget(ChannelTuneTarget target) async {
    _channelOverride = target.controller;
    _channelPausedAt = null;
    _playbackIntentShouldPlay = true;
    // Off air until this program starts: hold it behind the Coming up card.
    _beginChannelHold(target.item);
    if (_isTranscoding) {
      // Stopped, not just paused, before its server session ends: a paused
      // player still reads ahead, and the stream cut off under it (above all
      // one only just opened, when channels are changed quickly) came back
      // as a playback error. Anything it still raises is ignored.
      _leavingChannelProgram = true;
      try {
        await player?.stop();
      } catch (e) {
        appLogger.d('Virtual channel: could not stop before a channel change', error: e);
      }
      await _endChannelServerSession();
      _channelTiming?.mark('stop old stream');
      _leavingChannelProgram = false;
      if (!mounted || _shuttingDown) return false;
    }
    // Each program gets its own transcode session, so nothing aimed at the
    // old one can reach the new one.
    _playbackTranscodeSessionId = generateSessionIdentifier();

    final outcome = await _reloadMediaInPlace(
      metadata: target.item,
      selectedMediaIndex: target.mediaIndex ?? 0,
      selectedMediaSourceId: target.mediaSourceId,
      qualityPreset: target.playOriginal ? TranscodeQualityPreset.original : null,
      // A server that refused a program's file already: ask it to transcode.
      forceTranscode: target.playOriginal && _serverLimitServers.contains(target.item.serverId) ? true : null,
      resumePosition: target.offset,
      startPaused: _channelComingUp != null,
      // Stream ids belong to the old file: let preferences pick the tracks.
      useCurrentAudioStreamSelection: false,
      showErrorUi: false,
      reason: 'channel change',
    );
    if (!mounted || _shuttingDown) return false;
    if (outcome == MediaReloadOutcome.opened) {
      if (_channelComingUp != null) {
        // The Coming up card says it all; the banner returns at the start.
        _hideChannelBanner();
      } else {
        // A new program on the same channel gets the banner too.
        if (_channelBanner == null) _showChannelBanner(_peekOf(target));
        _scheduleChannelBannerHide();
      }
      return true;
    }
    if (outcome == MediaReloadOutcome.superseded) return false;
    if (target.controller.upNext != null) {
      // A break clip that would not play (an Archive clip the break service
      // could not get, say): skip the break, to the program it leads to,
      // behind the countdown until it starts.
      appLogger.w('Virtual channel: a break clip would not play ($outcome); skipping the break');
      ChannelTuneTarget? after;
      try {
        after = await target.controller.skipBreak();
      } catch (e, st) {
        appLogger.w('Virtual channel: could not skip a break', error: e, stackTrace: st);
      }
      if (!mounted || _shuttingDown) return false;
      if (after != null && after.controller.upNext == null) return _playChannelTarget(after);
    }
    // Rejected or failed: anything the attempt started on the new program's
    // server ends, and a new player takes over.
    appLogger.w('Virtual channel: could not change in place ($outcome); opening a new player');
    unawaited(_endServerSession(_onlineClientFor(target.item.serverId), transcodeId: _playbackTranscodeSessionId));
    await _openChannelTargetInNewPlayer(target);
    return false;
  }

  ChannelPeek _peekOf(ChannelTuneTarget target) {
    // A break clip: the banner names the channel and what airs next.
    if (target.controller.upNext case final upNext?) return upNext;
    final start = target.controller.startsAt ?? DateTime.now().subtract(target.offset);
    final length = Duration(milliseconds: target.item.durationMs ?? 0);
    return ChannelPeek(
      number: target.controller.channelNumber,
      name: target.controller.channelName,
      onAir: target.item,
      start: start,
      end: length > Duration.zero ? start.add(length) : null,
    );
  }

  /// Open [target] in a new player screen in place of this one.
  Future<void> _openChannelTargetInNewPlayer(ChannelTuneTarget target) async {
    await navigateToVideoPlayer(
      context,
      metadata: target.item,
      usePushReplacement: true,
      isOffline: _offlineLibraryMode,
      resolveWatchState: false,
      initialPosition: target.offset,
      explicitStartPolicy: true,
      channel: target.controller,
      selectedMediaIndex: target.mediaIndex,
      selectedMediaSourceId: target.mediaSourceId,
      selectedQualityPreset: target.playOriginal ? TranscodeQualityPreset.original : null,
    );
  }

  /// Show [peek] in the channel banner. It stays up while the change loads
  /// (at most several seconds) and hides shortly after the picture is back.
  void _showChannelBanner(ChannelPeek? peek) {
    if (peek == null) return;
    _channelBannerTimer?.cancel();
    _setPlayerState(() => _channelBanner = peek);
    _channelBannerTimer = Timer(const Duration(seconds: 8), _hideChannelBanner);
  }

  void _scheduleChannelBannerHide() {
    if (_channelBanner == null) return;
    _channelBannerTimer?.cancel();
    _channelBannerTimer = Timer(const Duration(seconds: 3), _hideChannelBanner);
  }

  void _hideChannelBanner() {
    _channelBannerTimer?.cancel();
    _channelBannerTimer = null;
    if (_channelBanner != null) _setPlayerState(() => _channelBanner = null);
  }

  /// When the current channel program starts later (the channel is off air
  /// until then, more than a few seconds), show the Coming up card for
  /// [item] and start a timer for the start; otherwise clear any waiting.
  /// [rebuild] is false only from initState.
  void _beginChannelHold(MediaItem item, {bool rebuild = true}) {
    _channelHoldTimer?.cancel();
    _channelHoldTimer = null;
    _channelProgramOpened = false;
    _channelStartOnOpen = false;
    final controller = _channel;
    final startsAt = controller?.startsAt;
    ({DateTime startsAt, ChannelPeek peek})? comingUp;
    if (controller != null && startsAt != null && startsAt.difference(DateTime.now()) > const Duration(seconds: 5)) {
      // Held for its start time: how long it took to load says little.
      _channelTiming = null;
      comingUp = (
        startsAt: startsAt,
        peek: ChannelPeek(number: controller.channelNumber, name: controller.channelName, onAir: item),
      );
      _channelHoldTimer = Timer(startsAt.difference(DateTime.now()), _releaseChannelHold);
    }
    if (comingUp == null && _channelComingUp == null) return;
    if (rebuild) {
      _setPlayerState(() => _channelComingUp = comingUp);
    } else {
      _channelComingUp = comingUp;
    }
  }

  /// The waited-for program's start time has come: play it, or, if it is
  /// still opening, as soon as it is open.
  void _releaseChannelHold() {
    _channelHoldTimer?.cancel();
    _channelHoldTimer = null;
    final comingUp = _channelComingUp;
    if (!mounted || _shuttingDown || comingUp == null) return;
    _setPlayerState(() => _channelComingUp = null);
    _showChannelBanner(comingUp.peek);
    _scheduleChannelBannerHide();
    final currentPlayer = player;
    if (_channelProgramOpened && currentPlayer != null) {
      unawaited(_playWithPlaybackIntent(currentPlayer));
    } else {
      _channelStartOnOpen = true;
    }
  }

  /// The channel's current program is open in the player.
  void _onChannelProgramOpened() {
    _channelProgramOpened = true;
    // The other TVs in the house see what is on here, and one can take it
    // over (which closes this player).
    _channel?.watching(
      _currentMetadata,
      stop: () {
        if (mounted && !_shuttingDown) unawaited(Navigator.of(context).maybePop());
      },
    );
    if (!_channelStartOnOpen) return;
    _channelStartOnOpen = false;
    final currentPlayer = player;
    if (currentPlayer != null && !currentPlayer.state.playing) unawaited(_playWithPlaybackIntent(currentPlayer));
  }

  /// Open the mini guide (Select or play/pause with the controls hidden); false when there is
  /// no channel or no other channel to show.
  bool _openMiniGuide() {
    if (_channel == null || _miniGuideOpen) return false;
    if (Provider.of<VirtualChannelsProvider>(context, listen: false).channels.isEmpty) return false;
    _hideChannelBanner();
    _setPlayerState(() => _miniGuideOpen = true);
    return true;
  }

  void _closeMiniGuide() {
    _miniGuideOpenedByBack = false;
    if (_miniGuideOpen) _setPlayerState(() => _miniGuideOpen = false);
  }

  /// Back pressed by the viewer. On a channel picked in the mini guide the
  /// first Back goes back to the guide; the next one leaves the player.
  Future<void> _handleViewerBack() async {
    if (_backReturnsToMiniGuide) {
      _backReturnsToMiniGuide = false;
      if (_openMiniGuide()) {
        _miniGuideOpenedByBack = true;
        return;
      }
    }
    await _handleBackButton();
  }

  /// Back pressed in the mini guide: closes it, and leaves the player too
  /// when Back was what opened it.
  void _backFromMiniGuide() {
    final leave = _miniGuideOpenedByBack;
    _closeMiniGuide();
    if (leave) unawaited(_handleBackButton());
  }

  /// From a program's details in the mini guide: never play it (or, with
  /// [wholeShow], its whole show) on its channel again. When it is what
  /// this channel airs right now, the channel moves straight on to what
  /// airs in its place.
  Future<void> _hideFromMiniGuide(VirtualChannel channel, GuideProgram program, {required bool wholeShow}) async {
    _closeMiniGuide();
    final provider = Provider.of<VirtualChannelsProvider>(context, listen: false);
    final latest = provider.channelById(channel.id);
    if (latest == null) return;
    final updated = latest.hideProgram(program.item, wholeShow: wholeShow);
    if (identical(latest, updated)) return;
    try {
      await provider.save(updated);
    } catch (e, st) {
      appLogger.w('Virtual channel: could not hide a program from the guide', error: e, stackTrace: st);
      if (mounted) showErrorSnackBar(context, t.virtualChannels.guideSaveFailed);
      return;
    }
    if (!mounted) return;
    showSuccessSnackBar(context, t.virtualChannels.programHidden);
    final now = DateTime.now();
    final airingHere = channel.id == _channel?.channelId && !program.start.isAfter(now) && program.end.isAfter(now);
    if (airingHere) await _tuneFromMiniGuide(updated);
  }

  /// The channel on screen couldn't play: tune it in again, to what airs
  /// now (from the "please stand by" card, by Select or on its own).
  void _retuneChannel() {
    final controller = _channel;
    if (controller == null || _channelChanging || !mounted || _shuttingDown) return;
    final channel = Provider.of<VirtualChannelsProvider>(context, listen: false).channelById(controller.channelId);
    if (channel != null) unawaited(_tuneFromMiniGuide(channel, quiet: true));
  }

  /// Tune to [channel], chosen in the mini guide: like a channel change,
  /// in this player, with the banner. [quiet] (a retry) shows no banner
  /// until it plays, and nothing when it can't.
  Future<void> _tuneFromMiniGuide(VirtualChannel channel, {bool quiet = false}) async {
    _closeMiniGuide();
    if (_channelChanging || !mounted) return;
    final provider = Provider.of<VirtualChannelsProvider>(context, listen: false);
    if (!quiet) _showChannelBanner(ChannelPeek(number: channel.number, name: channel.name));
    final timing = _channelTiming = ChannelStartTiming('${channel.number} ${channel.name} (from the guide)');
    _channelChanging = true;
    try {
      _setPlayerState(() {
        _episode.isLoadingNext = true;
      });
      ChannelTuneTarget? target;
      try {
        target = await provider.tune(channel);
      } catch (e, st) {
        appLogger.w('Virtual channel: could not tune from the guide', error: e, stackTrace: st);
      }
      if (!mounted || _shuttingDown) return;
      if (target == null) {
        _hideChannelBanner();
        if (!quiet) showAppSnackBar(context, t.virtualChannels.nothingOnNow(channel: channel.name));
        return;
      }
      timing.mark('schedule');
      if (!quiet) {
        _showChannelBanner(_peekOf(target));
        _backReturnsToMiniGuide = true;
      }
      await _playChannelTarget(target);
    } finally {
      _channelChanging = false;
      if (mounted) _clearEpisodeLoadingFlags();
    }
    // Channel presses that came in meanwhile.
    final pending = _pendingChannelDelta;
    if (mounted && pending != 0) {
      _pendingChannelDelta = 0;
      unawaited(_tuneVirtualChannel(pending));
    }
  }

  /// A later program was chosen in the mini guide: offer a reminder that
  /// switches to it when it starts.
  void _announceLaterProgram(VirtualChannel channel, GuideProgram program) {
    _closeMiniGuide();
    unawaited(offerReminder(context, channel, item: program.item, start: program.start));
  }

  /// A late stage of a channel program start: the first frame, or playback
  /// starting. Once both are in, the timing goes to the log.
  void _onChannelStartStage(String stage) {
    final timing = _channelTiming;
    if (timing == null) return;
    if (stage == 'first frame' && !_firstFrame.uiReady.value) return;
    timing.mark(stage);
    if (!timing.has('first frame') || !timing.has('playing')) return;
    _channelTiming = null;
    appLogger.i(timing.summary(note: _isTranscoding ? 'server converting' : 'playing the file as is'));
  }

  /// Once a channel's program is playing, work out what the channels either
  /// side of it air, after a moment so it does not slow this start.
  void _prepareChannelNeighbors() {
    final controller = _channel;
    if (controller == null) return;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted && !_shuttingDown && identical(_channel, controller)) controller.prepareNeighbors();
      }),
    );
  }

  /// Open the "Seen it?" card for the program on air (from the options),
  /// in place of the options.
  void _openChannelSeenIt() {
    if (_channelCreditsKey.currentState?.open() != true) return;
    if (_chromeController.controlsVisible) _chromeController.toggle();
  }

  /// The server the program on air comes from, or null when it is offline.
  MediaServerClient? _channelItemClient() => _onlineClientFor(_currentMetadata.serverId);

  /// The server [serverId] names when it is online, or null. Safe during
  /// build (no listening, no `read`).
  MediaServerClient? _onlineClientFor(String? serverId) {
    final id = serverIdOrNull(serverId);
    if (id == null) return null;
    final manager = Provider.of<MultiServerProvider>(context, listen: false).serverManager;
    return manager.isClientOnline(id) ? manager.getClient(id) : null;
  }

  /// End this program's transcode on the server. A channel sends no stopped
  /// report (it records no watch progress), so without this every program
  /// left behind, by surfing especially, keeps a transcode running until
  /// the server reaps it, and the server's session limits fill up.
  Future<void> _endChannelServerSession() => _endServerSession(
    _channelSessionClient,
    transcodeId: _playbackTranscodeSessionId,
    playSessionId: _playbackPlaySessionId,
  );

  /// End the transcode [transcodeId] (Plex) or the encodings of
  /// [playSessionId] (Jellyfin, Emby) on [client]. Failures are logged.
  Future<void> _endServerSession(
    MediaServerClient? client, {
    required String transcodeId,
    String? playSessionId,
  }) async {
    try {
      switch (client) {
        case final PlexClient plex:
          await plex.stopTranscodeSession(transcodeId);
        case final JellyfinClient jellyfin:
          if (playSessionId != null) await jellyfin.stopActiveEncodings(playSessionId);
        default:
          break;
      }
    } catch (e, st) {
      appLogger.d('Virtual channel: could not end a server session', error: e, stackTrace: st);
    }
  }
}
