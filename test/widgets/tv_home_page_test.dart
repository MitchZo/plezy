import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/widgets/cycling_media_backdrop.dart';
import 'package:plezy/widgets/optimized_media_image.dart' show ClearLogoImage;
import 'package:plezy/widgets/tv_hero_layout.dart';
import 'package:plezy/widgets/tv_home_page.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
    LocaleSettings.setLocaleSync(AppLocale.en);
  });

  MediaItem movie(
    String id, {
    int? addedAt,
    String? guid,
    String? serverId,
    MediaKind kind = MediaKind.movie,
    String? clearLogoPath,
    String? grandparentId,
    String? title,
  }) => testMediaItem(
    id: id,
    backend: MediaBackend.plex,
    kind: kind,
    title: title ?? 'Title $id',
    summary: 'Synopsis for $id.',
    guid: guid,
    addedAt: addedAt,
    serverId: serverId ?? 'server_1',
    clearLogoPath: clearLogoPath,
    grandparentId: grandparentId,
  );

  MediaHub row(String identifier, List<MediaItem> items) => MediaHub(
    id: identifier,
    identifier: identifier,
    title: identifier,
    type: 'movie',
    items: items,
    size: items.length,
  );

  group('recentlyAddedSlides', () {
    test('takes only Recently Added rows, newest first', () {
      final slides = recentlyAddedSlides([
        row('home.continue', [movie('resume', addedAt: 900)]),
        row('home.movies.recent', [movie('old', addedAt: 100), movie('new', addedAt: 300)]),
        row('movie.toprated', [movie('top', addedAt: 800)]),
        row('home.television.recent', [movie('show', addedAt: 200, kind: MediaKind.show)]),
      ]);

      expect(slides.map((item) => item.id), ['new', 'show', 'old']);
    });

    test('caps the carousel at eight slides', () {
      final slides = recentlyAddedSlides([
        row('home.movies.recent', [for (var i = 0; i < 12; i++) movie('m$i', addedAt: i)]),
      ]);

      expect(slides.map((item) => item.id), ['m11', 'm10', 'm9', 'm8', 'm7', 'm6', 'm5', 'm4']);
    });

    test('one slide per title when two Recently Added rows hold the same title', () {
      final slides = recentlyAddedSlides([
        row('home.movies.recent', [movie('a', addedAt: 10, guid: 'plex://movie/robot', serverId: 'server_1')]),
        row('movie.recentlyadded', [movie('a', addedAt: 20, guid: 'plex://movie/robot', serverId: 'server_2')]),
      ]);

      expect(slides, hasLength(1));
    });

    test('skips music and other non-video items', () {
      final slides = recentlyAddedSlides([
        row('home.music.recent', [movie('album', addedAt: 50, kind: MediaKind.album)]),
        row('home.movies.recent', [movie('film', addedAt: 10)]),
      ]);

      expect(slides.map((item) => item.id), ['film']);
    });
  });

  group('TvHomeCarousel', () {
    late FocusNode focusNode;
    late List<String> events;

    setUp(() {
      focusNode = FocusNode(debugLabel: 'tv_home_carousel');
      events = [];
      clearCarouselLogoCacheForTesting();
    });

    tearDown(() => focusNode.dispose());

    final slides = [movie('1', addedAt: 3), movie('2', addedAt: 2), movie('3', addedAt: 1)];

    Future<void> pumpCarousel(
      WidgetTester tester, {
      bool autoAdvance = true,
      List<MediaItem>? items,
      MediaServerClient? client,
      Size size = const Size(1920, 1080),
    }) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: monoTheme(dark: true),
            home: Material(
              child: TvHomeCarousel(
                items: items ?? slides,
                focusNode: focusNode,
                autoAdvance: autoAdvance,
                hideSpoilers: false,
                resolveClient: (_) => client,
                onSelect: (item) => events.add('details:${item.id}'),
                onNavigateUp: () => events.add('up'),
                onNavigateDown: () => events.add('down'),
                onNavigateToSidebar: () => events.add('sidebar'),
              ),
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    Future<void> dispose(WidgetTester tester) => tester.pumpWidget(const SizedBox());

    int activeDot(WidgetTester tester) {
      final widths = [
        for (var i = 0; i < slides.length; i++) tester.getSize(find.byKey(ValueKey('tv_home_carousel_dot_$i'))).width,
      ];
      final widest = widths.reduce((a, b) => a > b ? a : b);
      return widths.indexOf(widest);
    }

    double dotsOpacity(WidgetTester tester) =>
        tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('tv_home_carousel_dots'))).opacity;

    testWidgets('shows the text title and a short synopsis with no kicker and no pill', (tester) async {
      await pumpCarousel(tester);

      expect(find.text('RECENTLY ADDED · MOVIE'), findsNothing);
      expect(find.text('Title 1'), findsOneWidget);
      expect(find.byType(Image), findsNothing, reason: 'no clear logo, so the title is plain text');
      final synopsis = tester.widget<Text>(find.text('Synopsis for 1.'));
      expect(synopsis.maxLines, 3);
      expect(find.text('Play'), findsNothing);
      expect(find.text('More Info'), findsNothing);
      expect(focusNode.descendants, isEmpty);
      expect(activeDot(tester), 0);
      await dispose(tester);
    });

    testWidgets('a slide whose item has a clear logo shows the wordmark instead of the title', (tester) async {
      await pumpCarousel(
        tester,
        items: [
          movie('1', addedAt: 3, clearLogoPath: 'https://example.com/logo-1.png'),
          movie('2', addedAt: 2),
        ],
      );

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Title 1'), findsNothing);
      expect(find.text('Synopsis for 1.'), findsOneWidget);
      final logo = tester.getRect(find.byType(Image));
      final synopsis = tester.getRect(find.text('Synopsis for 1.'));
      expect(logo.left, synopsis.left, reason: 'the wordmark is left-aligned with the synopsis');

      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 2'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      await dispose(tester);
    });

    testWidgets('a clear logo that cannot load falls back to the text title', (tester) async {
      await pumpCarousel(tester, items: [movie('1', addedAt: 3, clearLogoPath: '/library/metadata/1/clearLogo')]);

      expect(find.byType(Image), findsNothing);
      expect(find.text('Title 1'), findsOneWidget);
      await dispose(tester);
    });

    for (final size in const [Size(1920, 1080), Size(2400, 1350), Size(960, 540)]) {
      testWidgets('the wordmark box is 44% of the width by 25% of the height at $size', (tester) async {
        await pumpCarousel(
          tester,
          size: size,
          items: [movie('1', addedAt: 3, clearLogoPath: 'https://example.com/logo-1.png')],
        );

        final box = tester.getRect(find.byType(ClearLogoImage));
        expect(box.width, closeTo(size.width * 0.335, 0.01));
        expect(box.height, closeTo(size.height * 0.21, 0.01));
        final logo = tester.getRect(find.byType(Image));
        expect(logo.bottomLeft, box.bottomLeft, reason: 'the wordmark sits bottom-left in its box, on the synopsis');
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
        await dispose(tester);
      });
    }

    for (final size in const [Size(1920, 1080), Size(960, 540)]) {
      testWidgets('the text block sits top-left and its type scales with the screen at $size', (tester) async {
        await pumpCarousel(
          tester,
          size: size,
          items: [
            movie('1', addedAt: 3, clearLogoPath: 'https://example.com/logo-1.png'),
            movie('2', addedAt: 2),
          ],
        );

        final h = size.height / 1080;
        final box = tester.getRect(find.byType(ClearLogoImage));
        final synopsis = find.text('Synopsis for 1.');
        expect(box.top, closeTo(360 * h, 0.5), reason: 'the block hangs from the top of the hero');
        expect(tester.getRect(synopsis).top, closeTo(box.bottom + 12 * h, 0.5), reason: 'synopsis hugs the box');
        expect(tester.widget<Text>(synopsis).style!.fontSize, closeTo(23 * h, 0.01));
        await dispose(tester);
      });
    }

    testWidgets('the dots are pinned to the bottom of the hero and the synopsis may run three lines', (tester) async {
      await pumpCarousel(tester, size: const Size(960, 540));

      final hero = tester.getRect(find.byType(TvHomeCarousel));
      final dots = tester.getRect(find.byKey(const ValueKey('tv_home_carousel_dots')));
      expect(hero.bottom - dots.bottom, closeTo(110 * 0.5, 0.5));
      expect(dots.height, closeTo(18 * 0.5, 0.01));
      expect(tester.getSize(find.byKey(const ValueKey('tv_home_carousel_dot_0'))).width, closeTo(54 * 0.5, 0.01));
      expect(tester.widget<Text>(find.text('Synopsis for 1.')).maxLines, 3);
      expect(find.byKey(const ValueKey('tv_home_hero_tuner')), findsNothing);
      await dispose(tester);
    });

    testWidgets('zero synopsis lines hides the synopsis entirely', (tester) async {
      await SettingsService.instance.write(
        SettingsService.heroLayout,
        HeroLayout.defaults.set(HeroLayoutField.synopsisLines, 0).encode(),
      );
      await pumpCarousel(tester);

      expect(find.text('Title 1'), findsOneWidget);
      expect(find.text('Synopsis for 1.'), findsNothing);
      await dispose(tester);
    });

    testWidgets('the tuner takes over the remote, adjusts the layout live, keeps it, and Done closes it', (
      tester,
    ) async {
      await SettingsService.instance.write(SettingsService.heroLayoutTuner, true);
      await pumpCarousel(tester, items: [movie('1', addedAt: 3, clearLogoPath: 'https://example.com/logo-1.png')]);

      expect(find.byKey(const ValueKey('tv_home_hero_tuner')), findsOneWidget);
      final before = tester.getRect(find.byType(ClearLogoImage));
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump();
      final after = tester.getRect(find.byType(ClearLogoImage));
      expect(
        after.width - before.width,
        closeTo(1920 * 0.005, 0.01),
        reason: 'right grows the wordmark width one step',
      );
      expect(after.bottomLeft, before.bottomLeft);
      expect(
        HeroLayout.decode(SettingsService.instance.read(SettingsService.heroLayout))[HeroLayoutField.wordmarkWidth],
        closeTo(0.34, 1e-9),
      );
      expect(events, isEmpty, reason: 'the slide did not change and nothing navigated');

      await press(tester, LogicalKeyboardKey.select);
      await tester.pump();
      expect(tester.getRect(find.byType(ClearLogoImage)).width, before.width, reason: 'select resets the field');

      for (var i = 0; i < HeroLayoutField.values.length; i++) {
        await press(tester, LogicalKeyboardKey.arrowDown);
      }
      await press(tester, LogicalKeyboardKey.select);
      await tester.pump();
      expect(SettingsService.instance.read(SettingsService.heroLayoutTuner), isFalse);
      expect(find.byKey(const ValueKey('tv_home_hero_tuner')), findsNothing);
      expect(events, isEmpty);
      await dispose(tester);
    });

    testWidgets('the backdrop is anchored top-centre with cover fit', (tester) async {
      await pumpCarousel(tester);

      final backdrop = tester.widget<CyclingMediaBackdrop>(find.byType(CyclingMediaBackdrop));
      expect(backdrop.alignment, Alignment.topCenter);
      expect(backdrop.fit, BoxFit.cover);
      await dispose(tester);
    });

    testWidgets('a slide with no logo fits its text title in the wordmark box on two lines', (tester) async {
      const long = 'The Lord of the Rings: The Return of the King';
      await pumpCarousel(
        tester,
        items: [
          movie('1', addedAt: 3, title: long),
          movie('2', addedAt: 2),
        ],
      );

      final box = tester.getRect(find.byType(ClearLogoImage));
      expect(box.width, closeTo(643.2, 0.01));
      expect(box.height, closeTo(226.8, 0.01));
      final title = find.text(long);
      expect(tester.widget<Text>(title).maxLines, 2);
      final paragraph = tester.renderObject<RenderParagraph>(title);
      expect(paragraph.didExceedMaxLines, isFalse, reason: 'the title shrinks rather than ellipsizing');
      final rect = tester.getRect(title);
      expect(rect.bottomLeft, box.bottomLeft);
      expect(rect.width, lessThanOrEqualTo(box.width));
      expect(rect.height, lessThanOrEqualTo(box.height));
      expect(rect.height / tester.widget<Text>(title).style!.fontSize!, closeTo(2, 0.1));

      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(seconds: 1));
      expect(
        tester.widget<Text>(find.text('Title 2')).style!.fontSize,
        closeTo(226.8 / 2, 0.01),
        reason: 'a short title takes half the box height, one line of two',
      );
      await dispose(tester);
    });

    testWidgets('fetches a missing logo once per slide set and caches it for the session', (tester) async {
      final client = _LogoClient({'show-9': 'https://example.com/show-9.png'});
      final items = [
        movie('ep-1', addedAt: 3, kind: MediaKind.episode, grandparentId: 'show-9'),
        movie('2', addedAt: 2),
      ];

      await pumpCarousel(tester, items: items, client: client);
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Title ep-1'), findsNothing);
      expect(client.fetched, unorderedEquals(['show-9', '2']));

      await dispose(tester);
      await pumpCarousel(tester, items: items, client: client);
      expect(find.byType(Image), findsOneWidget, reason: 'the cached logo paints on the first frame');
      expect(client.fetched, hasLength(2), reason: 'a second carousel reuses the session cache');
      await dispose(tester);
    });

    testWidgets('the page dots dim while the carousel does not have focus', (tester) async {
      await pumpCarousel(tester);
      expect(dotsOpacity(tester), 1);

      focusNode.unfocus();
      await tester.pump();
      expect(dotsOpacity(tester), lessThan(1));
      await dispose(tester);
    });

    testWidgets('advances every eight seconds and the active dot follows the slide', (tester) async {
      await pumpCarousel(tester);

      await tester.pump(TvHomeCarousel.advanceInterval - const Duration(milliseconds: 100));
      expect(find.text('Title 1'), findsOneWidget);
      expect(activeDot(tester), 0);

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 2'), findsOneWidget);
      expect(find.text('Title 1'), findsNothing);
      expect(activeDot(tester), 1);

      await tester.pump(TvHomeCarousel.advanceInterval - const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 3'), findsOneWidget);
      expect(find.text('Title 2'), findsNothing);
      expect(activeDot(tester), 2);

      await tester.pump(TvHomeCarousel.advanceInterval - const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 1'), findsOneWidget, reason: 'the carousel wraps to the first slide');
      await dispose(tester);
    });

    testWidgets('stepping left or right pauses the auto-advance until a short idle', (tester) async {
      await pumpCarousel(tester);

      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 2'), findsOneWidget);
      expect(activeDot(tester), 1);

      await tester.pump(TvHomeCarousel.advanceInterval);
      expect(find.text('Title 2'), findsOneWidget, reason: 'no auto-advance while the viewer is stepping');

      await tester.pump(TvHomeCarousel.resumeAfterIdle);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 3'), findsOneWidget, reason: 'auto-advance resumes after the idle');
      expect(find.text('Title 2'), findsNothing);
      await dispose(tester);
    });

    testWidgets('right and left step one slide each; right stops at the last slide', (tester) async {
      await pumpCarousel(tester);

      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 3'), findsOneWidget);
      expect(activeDot(tester), 2);

      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 3'), findsOneWidget);

      await press(tester, LogicalKeyboardKey.arrowLeft);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Title 2'), findsOneWidget);
      expect(activeDot(tester), 1);
      expect(events, isEmpty);
      await dispose(tester);
    });

    testWidgets('select on any slide opens its details', (tester) async {
      await pumpCarousel(tester);

      await press(tester, LogicalKeyboardKey.select);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.select);

      expect(events, ['details:1', 'details:2']);
      await dispose(tester);
    });

    testWidgets('down and up hand off; left from the first slide goes to the sidebar', (tester) async {
      await pumpCarousel(tester);

      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowRight);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(events, ['down', 'up']);

      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(events, ['down', 'up', 'sidebar']);
      await dispose(tester);
    });

    testWidgets('does not advance while auto-advance is off', (tester) async {
      await pumpCarousel(tester, autoAdvance: false);

      await tester.pump(TvHomeCarousel.advanceInterval * 2);
      expect(find.text('Title 1'), findsOneWidget);
      await dispose(tester);
    });
  });
}

class _LogoClient implements MediaServerClient {
  _LogoClient(this.logos);

  final Map<String, String> logos;
  final fetched = <String>[];

  @override
  Future<MediaItem?> fetchItem(String id) async {
    fetched.add(id);
    return testMediaItem(id: id, clearLogoPath: logos[id]);
  }

  @override
  String externalImageUrl(String url, {int? width, int? height, bool cover = true}) => url;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
