import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../focus/focusable_wrapper.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_server_client.dart';
import '../../mpv/mpv.dart';
import '../../utils/app_logger.dart';
import '../program_title.dart';

/// Plex's 0–10 rating as stars, to the nearest half star.
double starsFromRating(double rating) => ((rating.clamp(0, 10) / 2) * 2).round() / 2;

/// "3½" for 3.5 stars.
String starsLabel(double stars) {
  final whole = stars.floor();
  return stars - whole >= 0.5 ? (whole == 0 ? '½' : '$whole½') : '$whole';
}

/// When the credits prompt of a program [duration] long appears: where the
/// server's credits marker starts, or else 2 minutes before the end (the last
/// 5% of a program under 40 minutes). Null for a program of unknown length.
Duration? creditsStartFor(Duration duration, {Duration? markerStart}) {
  if (markerStart != null && markerStart > Duration.zero && markerStart < duration) return markerStart;
  if (duration <= Duration.zero) return null;
  final tail = duration < const Duration(minutes: 40) ? duration * 0.05 : const Duration(minutes: 2);
  return duration - tail;
}

/// The card a channel shows during a program's credits: "Seen it?", with
/// Mark as watched and a rating (five stars on Plex; thumbs up or down on
/// Jellyfin and Emby, which keep only likes). Rating also marks it watched.
/// Watching a channel marks nothing on its own; this is the only way.
///
/// The card never takes focus by itself, so the remote keeps changing
/// channels: [ChannelCreditsPromptState.takeFocus] (on Down) moves focus
/// into it, and Back closes it. A new program brings a new card.
class ChannelCreditsPrompt extends StatefulWidget {
  const ChannelCreditsPrompt({super.key, required this.player, required this.item, required this.client});

  final Player player;
  final MediaItem item;

  /// The server [item] is on, or null when it is offline: then nothing shows.
  final MediaServerClient? client;

  @override
  State<ChannelCreditsPrompt> createState() => ChannelCreditsPromptState();
}

enum _Saved { none, watched, rated, failed }

class ChannelCreditsPromptState extends State<ChannelCreditsPrompt> {
  final _scopeNode = FocusScopeNode(debugLabel: 'channel-credits-prompt');
  StreamSubscription<Duration>? _positionSubscription;
  Duration? _markerStart;
  bool _visible = false;
  bool _dismissed = false;

  /// Closes the card a moment after a rating or "watched" is saved.
  Timer? _closeTimer;
  bool _focused = false;
  bool _busy = false;
  _Saved _saved = _Saved.none;

  /// The rating saved, in stars (half steps from ½ to 5), or 5 / 1 for a
  /// thumb; 0 before one is saved.
  double _stars = 0;

  /// The stars picked with Left / Right, not saved until Select.
  double _choice = 0;
  bool _starsFocused = false;

  /// Watched before this airing (then there is nothing to mark), and when.
  bool _seenBefore = false;
  DateTime? _lastSeen;

  /// A rating was already on the server when the card loaded.
  bool _ratedBefore = false;

  @override
  void initState() {
    super.initState();
    _scopeNode.addListener(_onFocusChange);
    _positionSubscription = widget.player.streams.position.listen(_onPosition);
    _applyServerState(widget.item);
    unawaited(_loadMarker());
    unawaited(_loadServerState());
  }

  @override
  void didUpdateWidget(ChannelCreditsPrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.globalKey != widget.item.globalKey) {
      // The next program: a fresh card.
      _closeTimer?.cancel();
      _visible = false;
      _dismissed = false;
      _saved = _Saved.none;
      _markerStart = null;
      _applyServerState(widget.item);
      unawaited(_loadMarker());
      unawaited(_loadServerState());
    }
    if (oldWidget.player != widget.player) {
      unawaited(_positionSubscription?.cancel());
      _positionSubscription = widget.player.streams.position.listen(_onPosition);
    }
  }

  @override
  void dispose() {
    _closeTimer?.cancel();
    unawaited(_positionSubscription?.cancel());
    _scopeNode
      ..removeListener(_onFocusChange)
      ..dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted && _focused != _scopeNode.hasFocus) setState(() => _focused = _scopeNode.hasFocus);
  }

  Future<void> _loadMarker() async {
    final client = widget.client;
    final itemKey = widget.item.globalKey;
    if (client == null) return;
    try {
      final extras = await client.fetchPlaybackExtras(widget.item.id);
      final credits = extras.markers.where((m) => m.isCredits).toList()
        ..sort((a, b) => a.startTimeOffset.compareTo(b.startTimeOffset));
      // The last credits marker: an early one can be a cold-open recap.
      if (mounted && itemKey == widget.item.globalKey && credits.isNotEmpty) {
        _markerStart = credits.last.startTime;
      }
    } catch (e) {
      appLogger.d('Virtual channels: no markers for ${widget.item.id}', error: e);
    }
  }

  /// What the server says about [item]: watched before, and the rating
  /// given before (preloaded, to change if wanted).
  void _applyServerState(MediaItem item) {
    _seenBefore = item.isWatched;
    final lastViewedAt = item.lastViewedAt;
    _lastSeen = lastViewedAt == null || lastViewedAt <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(lastViewedAt * 1000);
    final numeric = widget.client?.capabilities.numericUserRating ?? true;
    final userRating = item.userRating;
    final liked = switch (item.raw?['UserData']) {
      final Map<dynamic, dynamic> data => data['Likes'],
      _ => null,
    };
    _stars = numeric
        ? (userRating != null && userRating > 0 ? starsFromRating(userRating) : 0)
        : switch (liked) {
            true => 5,
            false => 1,
            _ => 0,
          };
    _choice = _stars;
    _ratedBefore = _stars > 0;
  }

  /// Ask the server for the item's current watched state and rating: the
  /// channel's copy can be hours old.
  Future<void> _loadServerState() async {
    final client = widget.client;
    final itemKey = widget.item.globalKey;
    if (client == null) return;
    try {
      final fresh = await client.fetchItem(widget.item.id);
      if (fresh == null || !mounted || itemKey != widget.item.globalKey) return;
      // Keep a rating chosen while this was loading.
      if (_saved != _Saved.none || _starsFocused) return;
      setState(() => _applyServerState(fresh));
    } catch (e) {
      appLogger.d('Virtual channels: no watched state for ${widget.item.id}', error: e);
    }
  }

  void _onPosition(Duration position) {
    if (_dismissed || widget.client == null) return;
    final durationMs = widget.item.durationMs;
    final duration = durationMs != null ? Duration(milliseconds: durationMs) : widget.player.state.duration;
    final start = creditsStartFor(duration, markerStart: _markerStart);
    final show = start != null && position >= start;
    if (show != _visible && mounted) setState(() => _visible = show);
  }

  /// Move focus into the card if it is showing; false when it is not.
  bool takeFocus() {
    if (!_visible || _dismissed) return false;
    _scopeNode.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scopeNode.hasFocus) _scopeNode.nextFocus();
    });
    return true;
  }

  void _close() {
    _scopeNode.unfocus();
    setState(() => _dismissed = true);
  }

  Future<void> _markWatched() => _send(() => widget.client!.markWatched(widget.item), _Saved.watched);

  /// The stars bar got or lost focus: start the choice at the saved rating,
  /// the server's, or the middle.
  void _onStarsFocus(bool focused) {
    setState(() {
      _starsFocused = focused;
      if (focused && _choice == 0) {
        final userRating = widget.item.userRating;
        _choice = _stars > 0
            ? _stars
            : userRating != null && userRating > 0
            ? starsFromRating(userRating)
            : 2.5;
      }
    });
  }

  void _nudge(double by) => setState(() => _choice = (_choice + by).clamp(0.5, 5.0).toDouble());

  Future<void> _rate(double stars) {
    setState(() => _stars = _choice = stars);
    return _send(() async {
      final client = widget.client!;
      await client.rate(widget.item, stars * 2.0);
      // Marking it again would count another watch.
      if (!_seenBefore) await client.markWatched(widget.item);
    }, _Saved.rated);
  }

  Future<void> _send(Future<void> Function() action, _Saved done) async {
    if (_busy || widget.client == null) return;
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      setState(() => _saved = done);
      // Done with: show that it saved, then get out of the way.
      _closeTimer?.cancel();
      _closeTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) _close();
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: could not save watched state or rating', error: e, stackTrace: st);
      if (mounted) setState(() => _saved = _Saved.failed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final show = _visible && !_dismissed;
    return Positioned(
      right: 32,
      bottom: 32,
      child: IgnorePointer(
        ignoring: !show,
        child: AnimatedOpacity(
          opacity: show ? 1 : 0,
          duration: const Duration(milliseconds: 250),
          child: show ? _card(context) : const SizedBox.shrink(),
        ),
      ),
    );
  }

  Widget _card(BuildContext context) {
    final vc = t.virtualChannels;
    final theme = Theme.of(context);
    final muted = Colors.white.withValues(alpha: 0.7);
    final client = widget.client;
    final stars = client?.capabilities.numericUserRating ?? false;
    final status = switch (_saved) {
      _Saved.none => null,
      _Saved.watched => vc.markedWatched,
      _Saved.rated => vc.ratingSaved,
      _Saved.failed => vc.couldNotSave,
    };
    return FocusScope(
      node: _scopeNode,
      onKeyEvent: (_, event) => handleBackKeyAction(event, _close),
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: const Color(0xF21B1C20),
          borderRadius: const BorderRadius.all(Radius.circular(18)),
          border: Border.all(color: Colors.white.withValues(alpha: _focused ? 0.5 : 0.12)),
        ),
        child: DefaultTextStyle(
          style: const TextStyle(color: Colors.white),
          child: Column(
            mainAxisSize: .min,
            crossAxisAlignment: .stretch,
            children: [
              Text(
                programTitle(widget.item),
                maxLines: 1,
                overflow: .ellipsis,
                style: TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 2),
              Text(
                _seenBefore ? vc.rateItOnly : vc.seenIt,
                style: theme.textTheme.titleLarge?.copyWith(color: Colors.white, fontWeight: .w700),
              ),
              const SizedBox(height: 14),
              if (_seenBefore)
                Row(
                  children: [
                    Icon(Symbols.check_circle_rounded, color: muted, size: 20, fill: 1),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        switch (_lastSeen) {
                          final date? => vc.watchedBeforeOn(date: DateFormat.yMMMd().format(date)),
                          null => vc.watchedBefore,
                        },
                        style: TextStyle(color: muted, fontSize: 15),
                      ),
                    ),
                  ],
                )
              else
                _PromptButton(
                  icon: Symbols.check_rounded,
                  label: _saved == _Saved.watched || _saved == _Saved.rated ? vc.markedWatched : vc.markWatched,
                  onSelect: _markWatched,
                ),
              const SizedBox(height: 14),
              Text(
                _ratedBefore && _saved == _Saved.none
                    ? vc.yourRating
                    : _seenBefore
                    ? vc.rateItOnly
                    : vc.rateIt,
                style: TextStyle(color: muted, fontSize: 13),
              ),
              const SizedBox(height: 6),
              Row(
                children: stars
                    ? [
                        _StarBar(
                          value: _starsFocused || _stars == 0 ? _choice : _stars,
                          saved: _choice == _stars,
                          onFocusChange: _onStarsFocus,
                          onLeft: () => _nudge(-0.5),
                          onRight: () => _nudge(0.5),
                          onSave: () => unawaited(_rate(_choice)),
                          onTap: (value) => unawaited(_rate(value)),
                        ),
                      ]
                    : [
                        _PromptIcon(
                          icon: Symbols.thumb_up_rounded,
                          filled: _stars == 5,
                          semanticLabel: vc.liked,
                          onSelect: () => _rate(5),
                        ),
                        const SizedBox(width: 8),
                        _PromptIcon(
                          icon: Symbols.thumb_down_rounded,
                          filled: _stars == 1,
                          semanticLabel: vc.disliked,
                          onSelect: () => _rate(1),
                        ),
                      ],
              ),
              const SizedBox(height: 12),
              Text(
                _starsFocused && _choice != _stars
                    ? vc.starsKeys
                    : status ?? (_focused ? vc.backToClose : vc.pressDownToRate),
                style: TextStyle(color: muted, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PromptButton extends StatelessWidget {
  const _PromptButton({required this.icon, required this.label, required this.onSelect});

  final IconData icon;
  final String label;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return FocusableWrapper(
      onSelect: onSelect,
      semanticLabel: label,
      child: Material(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        child: InkWell(
          canRequestFocus: false,
          onTap: onSelect,
          borderRadius: const BorderRadius.all(Radius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Icon(icon, color: Colors.white, size: 22),
                const SizedBox(width: 10),
                Text(label, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: .w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PromptIcon extends StatelessWidget {
  const _PromptIcon({required this.icon, required this.filled, required this.semanticLabel, required this.onSelect});

  final IconData icon;
  final bool filled;
  final String semanticLabel;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return FocusableWrapper(
      onSelect: onSelect,
      semanticLabel: semanticLabel,
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 32, fill: filled ? 1 : 0, color: filled ? Colors.white : Colors.white70),
        ),
      ),
    );
  }
}

/// Five stars rated in half steps: Left / Right change the choice by half a
/// star and Select saves it. A tap on a star's left half picks the half.
class _StarBar extends StatelessWidget {
  const _StarBar({
    required this.value,
    required this.saved,
    required this.onFocusChange,
    required this.onLeft,
    required this.onRight,
    required this.onSave,
    required this.onTap,
  });

  final double value;

  /// [value] is the saved rating (not a choice still to save).
  final bool saved;
  final ValueChanged<bool> onFocusChange;
  final VoidCallback onLeft;
  final VoidCallback onRight;
  final VoidCallback onSave;
  final ValueChanged<double> onTap;

  static const _size = 32.0;
  static const _pad = 6.0;

  @override
  Widget build(BuildContext context) {
    final color = saved ? Colors.white : const Color(0xFFFFE14D);
    return FocusableWrapper(
      onSelect: onSave,
      onNavigateLeft: onLeft,
      onNavigateRight: onRight,
      onFocusChange: onFocusChange,
      semanticLabel: t.virtualChannels.rateIt,
      semanticValue: t.virtualChannels.starsOutOfFive(stars: starsLabel(value)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: _pad),
        child: Row(
          mainAxisSize: .min,
          children: [
            for (var n = 1; n <= 5; n++)
              GestureDetector(
                onTapUp: (details) => onTap(details.localPosition.dx < _size / 2 + _pad ? n - 0.5 : n.toDouble()),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: _pad),
                  child: Icon(
                    value >= n
                        ? Symbols.star_rounded
                        : value >= n - 0.5
                        ? Symbols.star_half_rounded
                        : Symbols.star_rounded,
                    size: _size,
                    fill: value >= n - 0.5 ? 1 : 0,
                    color: value >= n - 0.5 ? color : Colors.white70,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
