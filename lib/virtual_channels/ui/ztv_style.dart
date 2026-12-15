/// Ztv: the channels' early-2000s cable box look. Deep blue and purple
/// panels with light outlines, bold condensed type, and a solid yellow
/// highlight on whatever the remote is on.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../focus/card_focus_scope.dart';
import '../../media/media_item.dart';

/// The palette and type.
abstract final class Ztv {
  static const navy = Color(0xFF0B1650);
  static const indigo = Color(0xFF160E4A);
  static const ink = Color(0xFF050B30);

  static const cellTop = Color(0xFF14247A);
  static const cellBottom = Color(0xFF0E1A5C);
  static const cellLine = Color(0xFF3550D8);

  static const channelTop = Color(0xFF3550D8);
  static const channelBottom = Color(0xFF1F31A0);
  static const channelLine = Color(0xFF6F86F0);

  static const headerTop = Color(0xFF7A4BE0);
  static const headerBottom = Color(0xFF4B2A9E);
  static const headerLine = Color(0xFFB79BFF);

  static const movieTop = Color(0xFF3A2A8C);
  static const movieBottom = Color(0xFF261A66);
  static const movieLine = Color(0xFF6B54C8);

  static const badgeTop = Color(0xFF5B7BFF);
  static const badgeBottom = Color(0xFF2A3FC0);
  static const badgeLine = Color(0xFFA9BBFF);

  static const yellow = Color(0xFFFFE14D);
  static const white = Color(0xFFFFFFFF);

  /// Secondary text: times, counts, labels.
  static const sky = Color(0xFFA9BBFF);

  /// Descriptions.
  static const mist = Color(0xFFD6DEFF);

  static const family = 'Roboto Condensed';

  /// The screen behind channel pages.
  static const background = BoxDecoration(
    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [navy, indigo]),
  );

  /// Ztv text. The font is variable, so the weight is set on its axis too.
  /// With no [color], the text takes the colour around it (white, or dark
  /// inside a highlighted box).
  static TextStyle text(
    double size, {
    FontWeight weight = FontWeight.w600,
    Color? color,
    double? height,
    double? letterSpacing,
    List<Shadow>? shadows,
  }) => TextStyle(
    fontFamily: family,
    fontSize: size,
    fontWeight: weight,
    fontVariations: [ui.FontVariation('wght', weight.value.toDouble())],
    color: color,
    height: height,
    letterSpacing: letterSpacing,
    shadows: shadows,
  );

  /// The hard drop shadow titles get, like a set-top box's.
  static const dropShadow = [Shadow(color: ink, offset: Offset(2, 2))];
}

/// What a box is, which sets its colours.
enum ZtvTone {
  /// A show in the listings, or a plain row.
  cell(Ztv.cellTop, Ztv.cellBottom, Ztv.cellLine),

  /// A movie in the listings.
  movie(Ztv.movieTop, Ztv.movieBottom, Ztv.movieLine),

  /// A channel's number and name.
  channel(Ztv.channelTop, Ztv.channelBottom, Ztv.channelLine),

  /// Time bars and column headings.
  header(Ztv.headerTop, Ztv.headerBottom, Ztv.headerLine),

  /// The main action and the Ztv badge.
  badge(Ztv.badgeTop, Ztv.badgeBottom, Ztv.badgeLine),

  /// A row with no box until the remote is on it.
  bare(Colors.transparent, Colors.transparent, Colors.transparent);

  const ZtvTone(this.top, this.bottom, this.line);

  final Color top;
  final Color bottom;
  final Color line;
}

/// A bordered, shaded box in [tone]. Inside a [FocusableWrapper] with
/// `delegateFocusBorder`, it turns solid yellow with dark text while the
/// remote is on it (or always, with [highlighted]).
class ZtvBox extends StatelessWidget {
  const ZtvBox({
    super.key,
    required this.child,
    this.tone = ZtvTone.cell,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    this.highlighted = false,
    this.radius = 0,
  });

  final Widget child;
  final ZtvTone tone;
  final EdgeInsetsGeometry padding;
  final bool highlighted;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final focused = highlighted || (CardFocusScope.maybeOf(context) ?? false);
    final ink = focused ? Ztv.navy : Ztv.white;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: focused ? Ztv.yellow : null,
        gradient: focused
            ? null
            : LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [tone.top, tone.bottom]),
        border: Border.all(color: focused ? Ztv.white : tone.line, width: 2),
        borderRadius: radius == 0 ? null : BorderRadius.circular(radius),
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: ink),
        child: DefaultTextStyle.merge(
          style: Ztv.text(18, color: ink),
          child: ZtvFocus(focused: focused, child: child),
        ),
      ),
    );
  }
}

/// Tells text inside a [ZtvBox] whether the box is highlighted, so secondary
/// text can switch to a dark colour too.
class ZtvFocus extends InheritedWidget {
  const ZtvFocus({super.key, required this.focused, required super.child});

  final bool focused;

  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ZtvFocus>()?.focused ?? false;

  /// The secondary text colour inside the nearest box.
  static Color muted(BuildContext context) => of(context) ? Ztv.badgeBottom : Ztv.sky;

  @override
  bool updateShouldNotify(ZtvFocus oldWidget) => focused != oldWidget.focused;
}

/// The "Ztv" badge, as on the tab and in the guide's corner.
class ZtvBadge extends StatelessWidget {
  const ZtvBadge({super.key, this.size = 26});

  final double size;

  @override
  Widget build(BuildContext context) => ZtvBox(
    tone: ZtvTone.badge,
    radius: 6,
    padding: EdgeInsets.symmetric(horizontal: size * 0.5, vertical: size * 0.04),
    child: Text('Ztv', style: Ztv.text(size, weight: FontWeight.w800, shadows: Ztv.dropShadow)),
  );
}

/// The faint "Ztv" in the corner of the picture while a channel plays, like
/// a network's logo.
class ZtvBug extends StatelessWidget {
  const ZtvBug({super.key});

  @override
  Widget build(BuildContext context) => Positioned(
    top: 28,
    right: 48,
    child: IgnorePointer(
      child: ExcludeSemantics(
        child: Opacity(
          opacity: 0.4,
          child: Text(
            'Ztv',
            style: Ztv.text(
              38,
              weight: FontWeight.w800,
              color: Ztv.white,
              shadows: const [Shadow(color: Colors.black, offset: Offset(2, 2))],
            ),
          ),
        ),
      ),
    ),
  );
}

/// A time as a cable box writes it: "9:30P", or "21:30" on a 24-hour clock.
String ztvClock(DateTime time, {required bool is24Hour}) {
  final local = time.toLocal();
  if (is24Hour) return DateFormat('H:mm').format(local);
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  return '$hour:${local.minute.toString().padLeft(2, '0')}${local.hour < 12 ? 'A' : 'P'}';
}

/// The day as the guide heads it: "TUE 12/15".
String ztvDay(DateTime time) => DateFormat('EEE M/d').format(time.toLocal()).toUpperCase();

/// Whether [item] shows in the listings as a movie (purple) or a show (blue).
ZtvTone toneFor(MediaItem item) => item.grandparentTitle == null ? ZtvTone.movie : ZtvTone.cell;
