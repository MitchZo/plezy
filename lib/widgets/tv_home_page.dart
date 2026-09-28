import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../focus/key_event_utils.dart';
import '../i18n/strings.g.dart';
import '../media/media_hub.dart';
import '../media/media_item.dart';
import '../media/media_item_types.dart';
import '../media/media_kind.dart';
import '../media/media_server_client.dart';
import '../media/merged_item.dart';
import '../navigation/main_screen_scope.dart';
import '../theme/mono_tokens.dart';
import '../utils/app_logger.dart';
import '../utils/layout_constants.dart';
import '../utils/tone_mapped_logo_image.dart';
import 'cycling_media_backdrop.dart';
import 'fitting_title_text.dart';
import 'optimized_media_image.dart' show ClearLogoImage, blurArtwork;
import 'rasterized_gradient.dart';
import 'tv_browse_rail.dart';
import 'tv_spotlight_background.dart';

const _maxSlides = 8;
const _slideKinds = {MediaKind.movie, MediaKind.show, MediaKind.season, MediaKind.episode};
final _hubKeySeparators = RegExp(r'[^a-z0-9]+');

bool _isRecentlyAddedHub(MediaHub hub) {
  final tokens = (hub.identifier ?? hub.id).toLowerCase().split(_hubKeySeparators);
  return tokens.contains('recent') || tokens.contains('recentlyadded');
}

List<MediaItem> recentlyAddedSlides(List<MediaHub> rows) {
  final titles = mergeCopies([
    for (final hub in rows)
      if (_isRecentlyAddedHub(hub))
        for (final item in hub.items)
          if (_slideKinds.contains(item.kind)) MediaCopy(item, reachable: true),
  ]);
  int newest(MergedItem title) => title.copies.map((copy) => copy.item.addedAt ?? 0).max;
  mergeSort(titles, compare: (a, b) => newest(b).compareTo(newest(a)));
  return [for (final title in titles.take(_maxSlides)) title.displayItem];
}

final _fetchedLogos = <String, String?>{};

@visibleForTesting
void clearCarouselLogoCacheForTesting() => _fetchedLogos.clear();

String _logoOwnerId(MediaItem item) =>
    switch (item.kind) {
      MediaKind.episode => item.grandparentId,
      MediaKind.season => item.parentId,
      _ => null,
    } ??
    item.id;

class TvHomePage extends StatelessWidget {
  const TvHomePage({
    super.key,
    required this.carousel,
    required this.rows,
    required this.carouselShown,
    required this.spotlight,
    required this.resolveSpotlight,
    required this.resolveClient,
    required this.hideSpoilers,
    this.overlays = const [],
  });

  static const slideDuration = Duration(milliseconds: 450);

  final Widget? carousel;
  final Widget? rows;
  final bool carouselShown;
  final ValueListenable<MediaItem?> spotlight;
  final MediaItem? Function() resolveSpotlight;
  final MediaServerClient? Function(MediaItem? item) resolveClient;
  final bool hideSpoilers;
  final List<Widget> overlays;

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final showCarousel = carousel != null && carouselShown;
    return Material(
      color: bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final u = constraints.maxHeight / 1080;
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              _FullBleed(
                child: AnimatedSwitcher(
                  duration: slideDuration,
                  child: showCarousel
                      ? const SizedBox.expand()
                      : ValueListenableBuilder<MediaItem?>(
                          valueListenable: spotlight,
                          builder: (context, _, _) {
                            final item = resolveSpotlight();
                            return Stack(
                              fit: StackFit.expand,
                              children: [
                                TvSpotlightBackground(
                                  item: item,
                                  client: resolveClient(item),
                                  hideSpoilers: hideSpoilers,
                                  showInfo: false,
                                ),
                                ColoredBox(color: bg.withValues(alpha: 0.75)),
                              ],
                            );
                          },
                        ),
                ),
              ),
              if (carousel != null)
                AnimatedPositioned(
                  key: const ValueKey('tv_home_carousel'),
                  duration: slideDuration,
                  curve: Curves.easeOutCubic,
                  top: showCarousel ? 0 : -860 * u,
                  left: 0,
                  right: 0,
                  height: 860 * u,
                  child: carousel!,
                ),
              if (rows != null)
                AnimatedPositioned(
                  key: const ValueKey('tv_home_rows'),
                  duration: slideDuration,
                  curve: Curves.easeOutCubic,
                  top: (showCarousel ? 780 : 28) * u,
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: rows!,
                ),
              ...overlays,
            ],
          );
        },
      ),
    );
  }
}

class TvHomeCarousel extends StatefulWidget {
  const TvHomeCarousel({
    super.key,
    required this.items,
    required this.focusNode,
    required this.autoAdvance,
    required this.hideSpoilers,
    required this.resolveClient,
    required this.onSelect,
    this.onNavigateUp,
    this.onNavigateDown,
    this.onNavigateToSidebar,
  });

  static const advanceInterval = Duration(seconds: 8);
  static const resumeAfterIdle = Duration(seconds: 4);

  final List<MediaItem> items;
  final FocusNode focusNode;
  final bool autoAdvance;
  final bool hideSpoilers;
  final MediaServerClient? Function(MediaItem item) resolveClient;
  final ValueChanged<MediaItem> onSelect;
  final VoidCallback? onNavigateUp;
  final VoidCallback? onNavigateDown;
  final VoidCallback? onNavigateToSidebar;

  @override
  State<TvHomeCarousel> createState() => _TvHomeCarouselState();
}

class _TvHomeCarouselState extends State<TvHomeCarousel> {
  static const _switchDuration = Duration(milliseconds: 500);

  int _slide = 0;
  Timer? _advanceTimer;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChange);
    _scheduleAdvance(TvHomeCarousel.advanceInterval);
    _fetchMissingLogos();
  }

  @override
  void didUpdateWidget(TvHomeCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
    final slidesChanged = !const IterableEquality<String>().equals(
      oldWidget.items.map((item) => item.globalKey),
      widget.items.map((item) => item.globalKey),
    );
    if (slidesChanged) {
      _slide = 0;
      _fetchMissingLogos();
    }
    if (slidesChanged || oldWidget.autoAdvance != widget.autoAdvance) {
      _scheduleAdvance(TvHomeCarousel.advanceInterval);
    }
  }

  @override
  void dispose() {
    _advanceTimer?.cancel();
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _onFocusChange() => setState(() {});

  String? _logoPath(MediaItem item) {
    final path = item.clearLogoPath ?? _fetchedLogos[item.globalKey];
    return path == null || path.isEmpty ? null : path;
  }

  void _fetchMissingLogos() {
    for (final item in widget.items) {
      if (_logoPath(item) != null || _fetchedLogos.containsKey(item.globalKey)) continue;
      final client = widget.resolveClient(item);
      if (client != null) unawaited(_fetchLogo(item, client));
    }
  }

  Future<void> _fetchLogo(MediaItem item, MediaServerClient client) async {
    final String? logo;
    try {
      logo = (await client.fetchItem(_logoOwnerId(item)))?.clearLogoPath;
    } catch (error, stackTrace) {
      appLogger.d('Carousel logo lookup failed', error: error, stackTrace: stackTrace);
      return;
    }
    _fetchedLogos[item.globalKey] = logo;
    if (logo != null && mounted) setState(() {});
  }

  void _scheduleAdvance(Duration delay) {
    _advanceTimer?.cancel();
    if (!widget.autoAdvance || widget.items.length < 2) return;
    _advanceTimer = Timer(delay, () {
      setState(() => _slide = (_slide + 1) % widget.items.length);
      _scheduleAdvance(TvHomeCarousel.advanceInterval);
    });
  }

  void _step(int delta) {
    final next = _slide + delta;
    if (next < 0) {
      widget.onNavigateToSidebar?.call();
      return;
    }
    if (next >= widget.items.length) return;
    setState(() => _slide = next);
    _scheduleAdvance(TvHomeCarousel.resumeAfterIdle + TvHomeCarousel.advanceInterval);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final item = widget.items[_slide];
    final s = TvLayoutConstants.scaleOf(context);
    final screen = MediaQuery.sizeOf(context);
    final h = screen.height / 1080;
    final mono = tokens(context);
    final hasFocus = widget.focusNode.hasFocus;
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: dpadKeyHandler(
        onUp: widget.onNavigateUp,
        onDown: widget.onNavigateDown,
        onLeft: () => _step(-1),
        onRight: () => _step(1),
        onSelect: () => widget.onSelect(widget.items[_slide]),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            _FullBleed(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedSwitcher(
                    duration: _switchDuration,
                    child: KeyedSubtree(
                      key: ValueKey(item.globalKey),
                      child: _SlideArt(
                        item: item,
                        client: widget.resolveClient(item),
                        active: widget.autoAdvance,
                        height: constraints.maxHeight,
                      ),
                    ),
                  ),
                  RasterizedGradient(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [mono.bg, mono.bg.withValues(alpha: 0.85), mono.bg.withValues(alpha: 0)],
                      stops: const [0, 0.18, 0.6],
                    ),
                  ),
                  RasterizedGradient(
                    gradient: LinearGradient(
                      colors: [mono.bg.withValues(alpha: 0.7), mono.bg.withValues(alpha: 0)],
                      stops: const [0, 0.55],
                    ),
                  ),
                  RasterizedGradient(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [mono.bg.withValues(alpha: 0.6), mono.bg.withValues(alpha: 0)],
                      stops: const [0, 0.4],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: TvBrowseRailLayout.horizontalInsetForScale(s) + 16 * s,
              top: 80 * h,
              width: screen.width * 0.47,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSwitcher(
                    duration: _switchDuration,
                    layoutBuilder: (current, previous) =>
                        Stack(alignment: Alignment.topLeft, children: [...previous, ?current]),
                    child: KeyedSubtree(
                      key: ValueKey(item.globalKey),
                      child: _SlideText(
                        item: item,
                        logoPath: _logoPath(item),
                        client: widget.resolveClient(item),
                        hideSpoilers: widget.hideSpoilers,
                      ),
                    ),
                  ),
                  SizedBox(height: 28 * h),
                  AnimatedOpacity(
                    key: const ValueKey('tv_home_carousel_dots'),
                    opacity: hasFocus ? 1 : 0.4,
                    duration: mono.fast,
                    child: Row(
                      children: [
                        for (var i = 0; i < widget.items.length; i++) ...[
                          if (i > 0) SizedBox(width: 10 * h),
                          AnimatedContainer(
                            key: ValueKey('tv_home_carousel_dot_$i'),
                            duration: mono.normal,
                            width: (i == _slide ? 30 : 10) * h,
                            height: 10 * h,
                            decoration: BoxDecoration(
                              color: i == _slide ? mono.text : mono.text.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(5 * h),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlideArt extends StatelessWidget {
  const _SlideArt({required this.item, required this.client, required this.active, required this.height});

  final MediaItem item;
  final MediaServerClient? client;
  final bool active;
  final double height;

  @override
  Widget build(BuildContext context) {
    final width = MainScreenFocusScope.fullBleedWidthOf(context);
    final aspect = width / height;
    return blurArtwork(
      CyclingMediaBackdrop(
        mediaKey: item.globalKey,
        imagePaths: item.heroRotationPaths(containerAspectRatio: aspect),
        fallbackImagePaths: item.heroArtCandidates(containerAspectRatio: aspect),
        client: client,
        active: active,
        width: width,
        height: height,
        alignment: Alignment.topCenter,
        fallbackColor: tokens(context).surface,
      ),
    );
  }
}

class _SlideText extends StatelessWidget {
  const _SlideText({required this.item, required this.logoPath, required this.client, required this.hideSpoilers});

  static const _titleLines = 2;

  final MediaItem item;
  final String? logoPath;
  final MediaServerClient? client;
  final bool hideSpoilers;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final h = screen.height / 1080;
    final box = Size(screen.width * 0.25, screen.height * 0.15);
    final mono = tokens(context);
    final kind = item.kind == MediaKind.movie ? t.discover.movie : t.discover.tvShow;
    final summary = hideSpoilers && item.shouldHideSpoiler ? null : item.summary;
    final title = FittingTitleText(
      item.displayTitle,
      maxLines: _titleLines,
      alignment: Alignment.topLeft,
      style: TextStyle(
        color: mono.text,
        fontSize: box.height / _titleLines,
        height: 1,
        fontWeight: FontWeight.w800,
        letterSpacing: -2 * h,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${t.discover.recentlyAdded} · $kind'.toUpperCase(),
          style: TextStyle(color: mono.textMuted, fontSize: 18 * h, fontWeight: FontWeight.w700, letterSpacing: 2.5 * h),
        ),
        SizedBox(height: 8 * h),
        ClearLogoImage(
          client: client,
          logoPath: logoPath,
          width: box.width,
          height: box.height,
          fallbackWidth: box.width,
          alignment: Alignment.topLeft,
          logoToneTarget: logoToneTargetFor(surface: mono.bg, foreground: mono.text),
          fallbackBuilder: (context) => title,
        ),
        if (summary != null && summary.isNotEmpty) ...[
          SizedBox(height: 12 * h),
          Text(
            summary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: mono.textMuted, fontSize: 24 * h),
          ),
        ],
      ],
    );
  }
}

class _FullBleed extends StatelessWidget {
  const _FullBleed({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SideNavigationBleedBuilder(
      targetBleed: MainScreenFocusScope.foregroundLeftOf(context),
      child: child,
      builder: (context, bleed, child) => Positioned(
        top: 0,
        bottom: 0,
        left: -bleed,
        width: MainScreenFocusScope.fullBleedWidthOf(context),
        child: child!,
      ),
    );
  }
}
