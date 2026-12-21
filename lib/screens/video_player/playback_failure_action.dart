import '../../models/transcode_quality_preset.dart';
import '../../mpv/models.dart';

/// Highest fallback level the live-TV ladder will climb before giving up.
const int maxLiveFallbackLevel = 2;

/// What the player screen should do about one playback error.
enum PlaybackFailureAction {
  /// Server rejected the session with HTTP 500 — a bandwidth/transcoding limit.
  serverLimitDialog,

  /// Server could not read the file behind the item (HTTP 404).
  mediaUnreadableDialog,

  /// Server kept refusing the stream with HTTP 503 for the whole open phase.
  serverBusyDialog,

  /// A live retry already owns the player and its error UI.
  ignore,

  /// Climb one rung of the live-TV fallback ladder.
  liveRetry,

  /// Live ladder is exhausted and its last retry failed.
  liveInterrupted,

  /// Show the raw player error and leave the route.
  fatal,
}

/// Decides what [cause] plus the statuses seen on this open mean for playback.
///
/// Pure so the policy is testable without a live player screen, mirroring
/// [runLiveStreamRetry]. [fatalHttpStatuses] is the set of
/// [fatalPlaybackHttpStatuses] entries the player's log stream reported.
///
/// Live TV deliberately diverges on 404: an HLS segment that has rolled off the
/// playlist, or a transcode session restarting under us, answers 404 mid-stream,
/// and the bounded ladder exists to ride that out. Only on-demand playback
/// treats 404 as terminal, where it does mean the file is unreadable. 500 stays
/// terminal for both — a limit rejection is not something a retry clears. 503
/// arrives only as the open-phase watchdog's cause tag (it never latches into
/// [fatalHttpStatuses]); by then the reconnect loop has had its chances, so
/// on-demand playback surfaces it while live TV keeps its ladder.
///
/// An audio-output failure is checked first: the device stopped taking audio,
/// so a latched status or the live ladder would only re-open a stream into the
/// same dead output.
///
/// [PlayerError.openTimedOut] and [PlayerError.streamInitFailed] name no
/// status and no device fault, so they take the default path like any other
/// failed open: live TV climbs its ladder (a different stream may well decode),
/// on-demand playback is fatal.
PlaybackFailureAction resolvePlaybackFailureAction({
  required String? cause,
  required Set<int> fatalHttpStatuses,
  required bool isLive,
  required bool liveRetrying,
  required int liveFallbackLevel,
  required bool liveRetryFailed,
}) {
  if (cause == PlayerError.audioOutputFailed) return PlaybackFailureAction.fatal;

  if (cause == PlayerError.serverHttp500 || fatalHttpStatuses.contains(500)) {
    return PlaybackFailureAction.serverLimitDialog;
  }

  if (!isLive && (cause == PlayerError.serverHttp404 || fatalHttpStatuses.contains(404))) {
    return PlaybackFailureAction.mediaUnreadableDialog;
  }

  if (!isLive && cause == PlayerError.serverHttp503) {
    return PlaybackFailureAction.serverBusyDialog;
  }

  if (isLive) {
    if (liveRetrying) return PlaybackFailureAction.ignore;
    if (liveFallbackLevel < maxLiveFallbackLevel) return PlaybackFailureAction.liveRetry;
    if (liveRetryFailed) return PlaybackFailureAction.liveInterrupted;
  }

  return PlaybackFailureAction.fatal;
}

/// Whether the HTTP 500 dialog may offer to have the server transcode the item
/// instead.
///
/// The 500 itself stays terminal (see [resolvePlaybackFailureAction]): this
/// never retries the refused request. It only lets the viewer ask for a
/// different one: a Plex transcode with direct play withheld and no cap of
/// ours, so the server picks whatever output its limit admits, as Plex Web
/// does when the server will not serve the file. Only an on-demand Plex open
/// at Original quality qualifies, on a server that can transcode, and only
/// once per item ([fallbackAlreadyUsed]): a transcode that is refused too is
/// the server's final answer.
bool offersServerLimitTranscode({
  required bool isLive,
  required bool isPlexBacked,
  required bool serverSupportsTranscoding,
  required TranscodeQualityPreset requestedPreset,
  required bool fallbackAlreadyUsed,
}) {
  if (isLive || !isPlexBacked || !serverSupportsTranscoding) return false;
  return requestedPreset.isOriginal && !fallbackAlreadyUsed;
}
