/// The sleep timer's "Black out the screen": a dark screen in place of the
/// player, with a Ztv logo drifting and bouncing off the edges (and changing
/// colour at each bounce) like an old DVD player's screensaver. Any button
/// (or a tap) brings back what was playing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../i18n/strings.g.dart';
import '../virtual_channels/ui/ztv_style.dart';

class SleepBlackoutScreen extends StatefulWidget {
  const SleepBlackoutScreen({super.key, required this.onWake});

  /// Bring back what was playing, from the screen under this one.
  final Future<void> Function(BuildContext context) onWake;

  @override
  State<SleepBlackoutScreen> createState() => _SleepBlackoutScreenState();
}

class _SleepBlackoutScreenState extends State<SleepBlackoutScreen> with SingleTickerProviderStateMixin {
  bool _hintShown = true;
  bool _woken = false;
  Timer? _hintTimer;

  late final Ticker _ticker = createTicker(_move);
  Duration? _lastTick;
  Size _area = Size.zero;
  Offset _at = const Offset(80, 60);
  Offset _velocity = const Offset(_speed, _speed * 0.72);
  int _colour = 0;

  /// Points a second; slow, like the original.
  static const _speed = 70.0;
  static const _logo = Size(210, 92);

  /// The logo's colours, in turn: the guide's yellow, sky, purple, then a
  /// pink and a mint from the same family. Dimmed, so the room stays dark.
  static const _colours = [Ztv.yellow, Ztv.sky, Ztv.headerLine, Color(0xFFFF8AD0), Color(0xFF8AF5C8)];

  @override
  void initState() {
    super.initState();
    // A brief hint, then only the logo.
    _hintTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _hintShown = false);
    });
    unawaited(_ticker.start());
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  void _move(Duration elapsed) {
    final last = _lastTick;
    _lastTick = elapsed;
    if (last == null || _area == Size.zero) return;
    final seconds = (elapsed - last).inMicroseconds / Duration.microsecondsPerSecond;
    var x = _at.dx + _velocity.dx * seconds;
    var y = _at.dy + _velocity.dy * seconds;
    var vx = _velocity.dx;
    var vy = _velocity.dy;
    final maxX = _area.width - _logo.width;
    final maxY = _area.height - _logo.height;
    var bounced = false;
    if (x <= 0 || x >= maxX) {
      vx = -vx;
      x = x <= 0 ? 0 : maxX;
      bounced = true;
    }
    if (y <= 0 || y >= maxY) {
      vy = -vy;
      y = y <= 0 ? 0 : maxY;
      bounced = true;
    }
    setState(() {
      _at = Offset(x, y);
      _velocity = Offset(vx, vy);
      if (bounced) _colour = (_colour + 1) % _colours.length;
    });
  }

  void _wake() {
    if (_woken) return;
    _woken = true;
    final navigator = Navigator.of(context);
    navigator.pop();
    final below = navigator.overlay?.context;
    if (below != null && below.mounted) unawaited(widget.onWake(below));
  }

  @override
  Widget build(BuildContext context) {
    final colour = _colours[_colour];
    return PopScope(
      // Back wakes it too, like any other button.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _wake();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent) _wake();
          return KeyEventResult.handled;
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _wake,
          child: ColoredBox(
            color: Colors.black,
            child: LayoutBuilder(
              builder: (context, constraints) {
                _area = constraints.biggest;
                return Stack(
                  children: [
                    Positioned(
                      left: _at.dx,
                      top: _at.dy,
                      width: _logo.width,
                      height: _logo.height,
                      child: Opacity(
                        opacity: 0.55,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: colour, width: 4),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Center(
                            child: Text(
                              'Ztv',
                              style: Ztv.text(64, weight: FontWeight.w800, color: colour, height: 1),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Center(
                      child: AnimatedOpacity(
                        opacity: _hintShown ? 1 : 0,
                        duration: const Duration(milliseconds: 600),
                        child: Text(
                          t.videoControls.sleepBlackoutHint,
                          style: const TextStyle(color: Color(0xFF555555), fontSize: 18),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
