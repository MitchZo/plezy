import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_hub.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_theme.dart';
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

  MediaItem movie(String id, {int? addedAt, String? guid, String? serverId, MediaKind kind = MediaKind.movie}) =>
      testMediaItem(
        id: id,
        backend: MediaBackend.plex,
        kind: kind,
        title: 'Title $id',
        summary: 'Synopsis for $id.',
        guid: guid,
        addedAt: addedAt,
        serverId: serverId ?? 'server_1',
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
    });

    tearDown(() => focusNode.dispose());

    final slides = [movie('1', addedAt: 3), movie('2', addedAt: 2), movie('3', addedAt: 1)];

    Future<void> pumpCarousel(WidgetTester tester, {bool autoAdvance = true}) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: monoTheme(dark: true),
            home: Material(
              child: TvHomeCarousel(
                items: slides,
                focusNode: focusNode,
                autoAdvance: autoAdvance,
                hideSpoilers: false,
                resolveClient: (_) => null,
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

    testWidgets('shows the kicker, title, one-line synopsis and a single More Info pill', (tester) async {
      await pumpCarousel(tester);

      expect(find.text('RECENTLY ADDED · MOVIE'), findsOneWidget);
      expect(find.text('Title 1'), findsOneWidget);
      final synopsis = tester.widget<Text>(find.text('Synopsis for 1.'));
      expect(synopsis.maxLines, 1);
      expect(find.text('Play'), findsNothing);
      expect(find.text('More Info'), findsOneWidget);
      expect(focusNode.descendants, isEmpty, reason: 'the pill is an affordance, not a focus stop');
      expect(activeDot(tester), 0);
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
