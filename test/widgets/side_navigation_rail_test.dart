import 'dart:async';
import 'dart:ui' show PointerDeviceKind;
import 'package:plezy/media/ids.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/focus/input_mode_tracker.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/media/merged_library.dart';
import 'package:plezy/media/server_capabilities.dart';
import 'package:plezy/navigation/navigation_tabs.dart';
import 'package:plezy/profiles/profile.dart';
import 'package:plezy/profiles/active_profile_provider.dart';
import 'package:plezy/profiles/profile_avatar.dart';
import 'package:plezy/providers/catalog_sources_provider.dart';
import 'package:plezy/providers/companion_remote_provider.dart';
import 'package:plezy/providers/hidden_libraries_provider.dart';
import 'package:plezy/providers/libraries_provider.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/screens/profile/profile_switch_screen.dart';
import 'package:plezy/watch_together/watch_together.dart';
import 'package:plezy/services/multi_server_manager.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/theme/mono_tokens.dart';
import 'package:plezy/utils/platform_detector.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:plezy/widgets/companion_remote/remote_session_dialog.dart';
import 'package:plezy/widgets/side_navigation_rail.dart';
import 'package:provider/provider.dart';

import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';
import '../test_helpers/profile_stack.dart';
import '../test_helpers/theme.dart';

/// A server whose library fetch waits on [libraries], holding the provider in
/// its loading state (the rail then swaps the library rows for a spinner).
class _GatedLibrariesClient implements MediaServerClient {
  final libraries = Completer<List<MediaLibrary>>();

  @override
  ServerId get serverId => ServerId('server-a');

  @override
  String get serverName => 'Server A';

  @override
  MediaBackend get backend => MediaBackend.plex;

  @override
  ServerCapabilities get capabilities => ServerCapabilities.plex;

  @override
  Future<List<MediaLibrary>> fetchLibraries() => libraries.future;

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ServerClient implements MediaServerClient {
  _ServerClient(String id) : serverId = ServerId(id);

  @override
  final ServerId serverId;

  @override
  MediaBackend get backend => MediaBackend.plex;

  @override
  final Object authenticationSessionId = Object();

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Finder get _offlineGlyph =>
    find.descendant(of: find.byType(SideNavigationRail), matching: find.byIcon(Symbols.cloud_off_rounded));

/// Minimal source-bearing stand-in: the rail only reads [hasAnySource].
class _FakeCatalogSourcesProvider extends CatalogSourcesProvider {
  @override
  bool get hasAnySource => true;
}

MediaLibrary _library({
  required String id,
  required String title,
  required ServerId serverId,
  required String serverName,
  MediaKind kind = MediaKind.movie,
}) {
  return MediaLibrary(
    id: id,
    backend: MediaBackend.plex,
    title: title,
    kind: kind,
    serverId: serverId,
    serverName: serverName,
  );
}

List<MediaLibrary> _twoServerLibraries({bool withMusic = false}) => [
  for (final server in ['server-a', 'server-b']) ...[
    _library(id: 'films', title: 'Films', serverId: ServerId(server), serverName: server),
    _library(id: 'series', title: 'Series', serverId: ServerId(server), serverName: server, kind: MediaKind.show),
  ],
  if (withMusic)
    _library(
      id: 'tunes',
      title: 'Tunes',
      serverId: ServerId('server-a'),
      serverName: 'server-a',
      kind: MediaKind.artist,
    ),
];

String _mergedKey(List<MediaLibrary> libraries, MediaKind kind) =>
    mergeLibrariesByKind(libraries).whereType<MergedLibrary>().singleWhere((library) => library.kind == kind).globalKey;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

BoxDecoration? _railItemDecoration(WidgetTester tester, Finder item) {
  return tester.widget<Container>(find.descendant(of: item, matching: find.byType(Container)).first).decoration
      as BoxDecoration?;
}

AnimatedOpacity _railSurfaceOpacity(WidgetTester tester) {
  return tester
      .widgetList<AnimatedOpacity>(
        find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedOpacity)),
      )
      .singleWhere((widget) => widget.child is AnimatedContainer);
}

/// The Libraries header's expand/collapse chevron, matched by the symbol that
/// only the given state renders.
Finder _librariesChevron(IconData icon) {
  return find.descendant(of: find.widgetWithText(NavigationRailItem, 'Libraries'), matching: find.byIcon(icon));
}

class _TopBarProviders {
  _TopBarProviders._(this.profiles, this.watchTogether, this.companionRemote);

  final ProfileStack profiles;
  final WatchTogetherProvider watchTogether;
  final CompanionRemoteProvider companionRemote;

  static const activeName = 'Parent';

  static Future<_TopBarProviders> create() async {
    final profiles = await ProfileStack.create();
    await profiles.profiles.upsert(Profile.local(id: 'parent', displayName: activeName, createdAt: DateTime(2026)));
    await profiles.storage.setActiveProfileId('parent');
    await profiles.active.initialize();
    final providers = _TopBarProviders._(profiles, WatchTogetherProvider(), CompanionRemoteProvider());
    addTearDown(providers._dispose);
    return providers;
  }

  Future<void> _dispose() async {
    watchTogether.dispose();
    companionRemote.dispose();
    await profiles.dispose();
  }
}

List<String> _railItemLabelsTopToBottom(WidgetTester tester) {
  final items = find.byType(NavigationRailItem).evaluate().toList()
    ..sort(
      (a, b) => tester.getTopLeft(find.byWidget(a.widget)).dy.compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
    );
  return [for (final item in items) ?(item.widget as NavigationRailItem).collapsedLabel];
}

Future<void> _forceNonAppleTv() async {
  TvDetectionService.debugSetAppleTVOverride(null);
  await TvDetectionService.getInstance(forceTv: true);
  TvDetectionService.setForceTVSync(true);
  addTearDown(() => TvDetectionService.setForceTVSync(false));
}

String? _focusedRailItemLabel(WidgetTester tester) => tester
    .widgetList<NavigationRailItem>(find.byType(NavigationRailItem))
    .where((item) => item.focusNode.hasFocus)
    .singleOrNull
    ?.collapsedLabel;

Finder _railItem(String label) => find.byWidgetPredicate((w) => w is NavigationRailItem && w.collapsedLabel == label);

Future<void> _pumpBasicRail(
  WidgetTester tester, {
  GlobalKey<SideNavigationRailState>? sideNavKey,
  NavigationTabId selectedTab = NavigationTabId.discover,
  String? selectedLibraryKey,
  List<MediaLibrary> libraries = const [],
  bool isSidebarFocused = false,
  bool alwaysExpanded = false,
  double? height,
  CatalogSourcesProvider? catalogSources,
  ValueChanged<bool>? onFloatingPanelChanged,
  MultiServerProvider? servers,
  ValueChanged<NavigationTabId>? onDestinationSelected,
  ValueChanged<String>? onLibrarySelected,
  VoidCallback? onRefresh,
  _TopBarProviders? topBar,
}) async {
  await SettingsService.getInstance();

  final librariesProvider = LibrariesProvider();
  if (libraries.isNotEmpty) {
    await librariesProvider.updateLibraryOrder(libraries);
  }
  addTearDown(librariesProvider.dispose);

  final hiddenLibrariesProvider = HiddenLibrariesProvider();
  await hiddenLibrariesProvider.ensureInitialized();
  addTearDown(hiddenLibrariesProvider.dispose);

  final multiServerProvider = servers ?? testMultiServerProvider(MultiServerManager());
  if (servers == null) addTearDown(multiServerProvider.dispose);

  final rail = SideNavigationRail(
    key: sideNavKey,
    selectedTab: selectedTab,
    selectedLibraryKey: selectedLibraryKey,
    isSidebarFocused: isSidebarFocused,
    alwaysExpanded: alwaysExpanded,
    onDestinationSelected: onDestinationSelected ?? (_) {},
    onLibrarySelected: onLibrarySelected ?? (_) {},
    onFloatingPanelChanged: onFloatingPanelChanged,
    onRefresh: onRefresh,
  );

  await tester.pumpWidget(
    TranslationProvider(
      child: MultiProvider(
        providers: [
          ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
          ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
          ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          if (catalogSources != null) ChangeNotifierProvider<CatalogSourcesProvider>.value(value: catalogSources),
          if (topBar != null) ...[
            ChangeNotifierProvider<ActiveProfileProvider>.value(value: topBar.profiles.active),
            ChangeNotifierProvider<WatchTogetherProvider>.value(value: topBar.watchTogether),
            ChangeNotifierProvider<CompanionRemoteProvider>.value(value: topBar.companionRemote),
          ],
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: const [testMonoTokens]),
          home: Scaffold(
            body: height == null ? rail : SizedBox(height: height, child: rail),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    TvDetectionService.debugSetAppleTVOverride(null);
    TvDetectionService.setForceTVSync(false);
    LocaleSettings.setLocaleSync(AppLocale.en);
  });

  testWidgets('closed TV rail is slim and keeps primary icons centered', (tester) async {
    TvDetectionService.debugSetAppleTVOverride(true);
    addTearDown(() => TvDetectionService.debugSetAppleTVOverride(null));
    await SettingsService.getInstance();

    final librariesProvider = LibrariesProvider();
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                selectedTab: NavigationTabId.discover,
                isSidebarFocused: false,
                alwaysExpanded: false,
                onDestinationSelected: (_) {},
                onLibrarySelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.tvCollapsedWidth);

    final firstIconCenter = tester.getCenter(find.byType(AppIcon).first).dx;
    expect(firstIconCenter - tester.getTopLeft(rail).dx, closeTo(SideNavigationRailState.tvCollapsedWidth / 2, 0.1));

    final selectedItem = find.byType(NavigationRailItem).first;
    final selectedItemContainer = tester.widget<Container>(
      find.descendant(of: selectedItem, matching: find.byType(Container)).first,
    );
    // The per-item morph used to stack two `Opacity` subtrees, which cost a
    // saveLayer each on every frame of the 250 ms expand. It now crossfades via
    // colour alpha on the leaf, so a hidden indicator is a fully transparent
    // colour rather than an absent one. Either way it must be invisible.
    final indicatorColor = (selectedItemContainer.decoration as BoxDecoration?)?.color;
    expect(indicatorColor?.a ?? 0.0, 0.0);

    expect(_railSurfaceOpacity(tester).opacity, 0.0);
  });

  testWidgets('closed non-TV rail keeps an opaque surface', (tester) async {
    await _pumpBasicRail(tester);

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.collapsedWidth);
    expect(_railSurfaceOpacity(tester).opacity, 1.0);
  });

  testWidgets('closed desktop rail shows icon-only pill destinations', (tester) async {
    await _pumpBasicRail(tester);

    // Collapsed destinations are icon-only; labels appear only expanded.
    expect(find.text('Home'), findsNothing);

    final homeItem = find.byType(NavigationRailItem).first;
    final pillFinder = find.descendant(of: homeItem, matching: find.byType(Container)).first;
    expect(
      tester.getSize(pillFinder),
      const Size(NavigationRailItem.collapsedIndicatorWidth, NavigationRailItem.collapsedIndicatorHeight),
    );
    // Home is the selected tab: the pill carries the active indicator tint.
    expect(_railItemDecoration(tester, homeItem)?.color, testMonoTokens.text.withValues(alpha: 0.1));

    // Pill (and its icon) are centered in the rail.
    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(
      tester.getCenter(pillFinder).dx - tester.getTopLeft(rail).dx,
      closeTo(SideNavigationRailState.collapsedWidth / 2, 0.1),
    );
  });

  testWidgets('expanded rail destination uses a full-width stadium indicator', (tester) async {
    await _pumpBasicRail(tester, alwaysExpanded: true);

    final homeItem = find.byType(NavigationRailItem).first;
    final indicator = find.descendant(of: homeItem, matching: find.byType(Container)).first;
    expect(tester.getSize(indicator), const Size(SideNavigationRailState.expandedWidth - 24, 48));
    expect(_railItemDecoration(tester, homeItem)?.borderRadius, BorderRadius.circular(MonoTokens.radiusFull));
  });

  testWidgets('expanded TV rail keeps a transparent surface', (tester) async {
    TvDetectionService.debugSetAppleTVOverride(true);
    addTearDown(() => TvDetectionService.debugSetAppleTVOverride(null));
    await SettingsService.getInstance();

    final librariesProvider = LibrariesProvider();
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                selectedTab: NavigationTabId.discover,
                isSidebarFocused: true,
                alwaysExpanded: false,
                onDestinationSelected: (_) {},
                onLibrarySelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.expandedWidth);

    expect(_railSurfaceOpacity(tester).opacity, 0.0);
  });

  testWidgets('expanded rail keeps selected background outside sidebar keyboard focus', (tester) async {
    await _pumpBasicRail(tester, alwaysExpanded: true);

    final selectedItem = find.byType(NavigationRailItem).first;
    expect(_railItemDecoration(tester, selectedItem)?.color, testMonoTokens.text.withValues(alpha: 0.1));
  });

  testWidgets('D-pad sidebar focus hides selected item background after focus moves', (tester) async {
    final sideNavKey = GlobalKey<SideNavigationRailState>();
    await _pumpBasicRail(tester, sideNavKey: sideNavKey, isSidebarFocused: true, alwaysExpanded: true);

    sideNavKey.currentState!.focusActiveItem();
    await tester.pumpAndSettle();
    await _press(tester, LogicalKeyboardKey.arrowDown);

    final selectedItem = find.byType(NavigationRailItem).first;
    expect(_railItemDecoration(tester, selectedItem)?.color, isNull);
  });

  testWidgets('focusActiveItem focuses selected library and scrolls it into view', (tester) async {
    final sideNavKey = GlobalKey<SideNavigationRailState>();
    final libraries = List.generate(
      18,
      (index) => _library(id: '$index', title: 'Library $index', serverId: ServerId('server'), serverName: 'Server'),
    );
    final targetLibrary = libraries.last;

    await _pumpBasicRail(
      tester,
      sideNavKey: sideNavKey,
      selectedTab: NavigationTabId.libraries,
      selectedLibraryKey: targetLibrary.globalKey,
      libraries: libraries,
      isSidebarFocused: true,
      alwaysExpanded: true,
      height: 260,
    );

    final scrollable = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(Scrollable)).first;
    final scrollableState = tester.state<ScrollableState>(scrollable);
    expect(scrollableState.position.pixels, 0);

    sideNavKey.currentState!.focusActiveItem();
    await tester.pump();
    await tester.pumpAndSettle();

    final targetItemFinder = find.widgetWithText(NavigationRailItem, targetLibrary.title);
    expect(targetItemFinder, findsOneWidget);
    final targetItem = tester.widget<NavigationRailItem>(targetItemFinder);
    expect(targetItem.focusNode.hasFocus, isTrue);
    expect(scrollableState.position.pixels, greaterThan(0));

    final railRect = tester.getRect(find.byType(SideNavigationRail));
    final targetRect = tester.getRect(find.text(targetLibrary.title));
    expect(targetRect.top, greaterThanOrEqualTo(railRect.top));
    expect(targetRect.bottom, lessThanOrEqualTo(railRect.bottom));
  });

  testWidgets('focusActiveItem skips a remembered library row that has unmounted', (tester) async {
    await SettingsService.getInstance();
    final movies = _library(id: '1', title: 'Movies', serverId: ServerId('server-a'), serverName: 'Server A');

    final librariesProvider = LibrariesProvider();
    await librariesProvider.updateLibraryOrder([movies]);
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final client = _GatedLibrariesClient();
    final manager = MultiServerManager()..debugRegisterClientForTesting(client);
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    final sideNavKey = GlobalKey<SideNavigationRailState>();
    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                key: sideNavKey,
                selectedTab: NavigationTabId.libraries,
                selectedLibraryKey: movies.globalKey,
                isSidebarFocused: true,
                alwaysExpanded: true,
                onDestinationSelected: (_) {},
                onLibrarySelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    sideNavKey.currentState!.focusActiveItem();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRailItem>(find.widgetWithText(NavigationRailItem, 'Movies')).focusNode.hasFocus,
      isTrue,
    );
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();

    // A reload swaps the rows for a spinner; the remembered row's node keeps
    // its old context, so a null-context check still takes it for mounted.
    librariesProvider.initialize(multiServerProvider.aggregationService);
    unawaited(librariesProvider.loadLibraries());
    await tester.pump();
    expect(find.widgetWithText(NavigationRailItem, 'Movies'), findsNothing);

    sideNavKey.currentState!.focusActiveItem();
    await tester.pump();

    expect(
      tester.widget<NavigationRailItem>(find.widgetWithText(NavigationRailItem, 'Libraries')).focusNode.hasFocus,
      isTrue,
    );

    client.libraries.complete([movies]);
    await tester.pumpAndSettle();
  });

  testWidgets('Explore item follows the showExploreTab appearance setting', (tester) async {
    final catalogSources = _FakeCatalogSourcesProvider();
    addTearDown(catalogSources.dispose);

    await _pumpBasicRail(tester, alwaysExpanded: true, catalogSources: catalogSources);
    expect(find.widgetWithText(NavigationRailItem, 'Explore'), findsOneWidget);

    await SettingsService.instance.write(SettingsService.showExploreTab, false);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(NavigationRailItem, 'Explore'), findsNothing);

    await SettingsService.instance.write(SettingsService.showExploreTab, true);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(NavigationRailItem, 'Explore'), findsOneWidget);
  });

  testWidgets('collapsing the Libraries section survives a fresh rail', (tester) async {
    final movies = _library(id: '1', title: 'Movies', serverId: ServerId('server-a'), serverName: 'Server A');

    await _pumpBasicRail(tester, alwaysExpanded: true, libraries: [movies]);
    expect(_librariesChevron(Symbols.expand_less_rounded), findsOneWidget);

    await tester.tap(find.widgetWithText(NavigationRailItem, 'Libraries'));
    await tester.pumpAndSettle();
    expect(_librariesChevron(Symbols.expand_more_rounded), findsOneWidget);
    expect(SettingsService.instance.read(SettingsService.librariesSectionExpanded), isFalse);

    // Tear the rail down so the next pump builds a brand-new State — the app
    // restart the session-only flag used to lose (#1896).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    await _pumpBasicRail(tester, alwaysExpanded: true, libraries: [movies]);
    expect(_librariesChevron(Symbols.expand_more_rounded), findsOneWidget);
  });

  testWidgets('a collapsed Libraries section keeps its rows out of D-pad order', (tester) async {
    await SettingsService.getInstance();
    await SettingsService.instance.write(SettingsService.librariesSectionExpanded, false);

    final movies = _library(id: '1', title: 'Movies', serverId: ServerId('server-a'), serverName: 'Server A');

    final librariesProvider = LibrariesProvider();
    await librariesProvider.updateLibraryOrder([movies]);
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    final sideNavKey = GlobalKey<SideNavigationRailState>();
    NavigationTabId? selectedTab;

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                key: sideNavKey,
                selectedTab: NavigationTabId.discover,
                isSidebarFocused: true,
                alwaysExpanded: true,
                onDestinationSelected: (tab) => selectedTab = tab,
                onLibrarySelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    sideNavKey.currentState!.focusActiveItem();
    await tester.pumpAndSettle();

    // Home -> Libraries -> Search. The Movies row is skipped while collapsed.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);

    expect(selectedTab, NavigationTabId.search);
  });

  testWidgets('collapsed rail with expanded Libraries skips focus-excluded library rows', (tester) async {
    // The library rows render under ExcludeFocus while the rail is collapsed
    // even though the Libraries section pref is expanded; targeting one used
    // to swallow DOWN forever, cutting off everything below the header.
    await SettingsService.getInstance();
    await SettingsService.instance.write(SettingsService.librariesSectionExpanded, true);

    final movies = _library(id: '1', title: 'Movies', serverId: ServerId('server-a'), serverName: 'Server A');

    final librariesProvider = LibrariesProvider();
    await librariesProvider.updateLibraryOrder([movies]);
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    final sideNavKey = GlobalKey<SideNavigationRailState>();
    NavigationTabId? selectedTab;

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: InputModeTracker(
            child: MaterialApp(
              theme: ThemeData(extensions: const [testMonoTokens]),
              home: Scaffold(
                body: SideNavigationRail(
                  key: sideNavKey,
                  selectedTab: NavigationTabId.discover,
                  isSidebarFocused: false,
                  alwaysExpanded: false,
                  onDestinationSelected: (tab) => selectedTab = tab,
                  onLibrarySelected: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    sideNavKey.currentState!.focusActiveItem();
    await tester.pumpAndSettle();

    // Home -> Libraries -> Search. The Movies row stays out of D-pad order
    // while the rail is collapsed, so DOWN lands on the next real row.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);

    expect(selectedTab, NavigationTabId.search);
  });

  testWidgets('hover expands the rail as an overlay and collapses on exit', (tester) async {
    await SettingsService.getInstance();

    final librariesProvider = LibrariesProvider();
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    final scrimReports = <bool>[];

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                selectedTab: NavigationTabId.discover,
                isSidebarFocused: false,
                alwaysExpanded: false,
                onDestinationSelected: (_) {},
                onFloatingPanelChanged: scrimReports.add,
                onLibrarySelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.collapsedWidth);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(799, 599));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rail));
    await tester.pumpAndSettle();

    // Floating overlays read as an M3E modal panel: extra-rounded trailing
    // corners and an edge shadow, and the shell is told to scrim content.
    final surface = _railSurfaceOpacity(tester).child! as AnimatedContainer;
    final surfaceDecoration = surface.decoration! as BoxDecoration;
    expect(
      surfaceDecoration.borderRadius,
      const BorderRadius.horizontal(right: Radius.circular(SideNavigationRailState.overlayCornerRadius)),
    );
    expect(surfaceDecoration.boxShadow, isNotEmpty);
    expect(scrimReports.last, isTrue);

    expect(tester.getSize(rail).width, SideNavigationRailState.expandedWidth);

    await gesture.moveTo(tester.getBottomRight(rail) + const Offset(100, -10));
    await tester.pumpAndSettle();

    expect(tester.getSize(rail).width, SideNavigationRailState.collapsedWidth);
    expect(scrimReports.last, isFalse);
  });

  /// An always-open rail is docked: hovering it must not report a floating
  /// panel, or the shell scrims the app behind an already-visible sidebar.
  testWidgets('always-open rail reports no floating panel on hover', (tester) async {
    final scrimReports = <bool>[];
    await _pumpBasicRail(tester, alwaysExpanded: true, onFloatingPanelChanged: scrimReports.add);

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.expandedWidth);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(799, 599));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rail));
    await tester.pumpAndSettle();

    expect(scrimReports, isNot(contains(true)));

    // Toggling always-open off while still hovered converts the docked rail
    // into a floating panel — the shell must be told to scrim.
    await _pumpBasicRail(tester, alwaysExpanded: false, onFloatingPanelChanged: scrimReports.add);
    expect(scrimReports.last, isTrue);

    await gesture.moveTo(tester.getBottomRight(rail) + const Offset(100, -10));
    await tester.pumpAndSettle();
    expect(scrimReports.last, isFalse);
  });

  /// #2079: the TV rail is transparent so the full-bleed backdrop shows
  /// through a *docked* rail, which the shell displaces content around. A
  /// hover/touch panel floats over content at the collapsed offset instead,
  /// so a transparent one leaves the menu unreadable on top of the artwork.
  testWidgets('TV hover panel paints a surface over the content it covers', (tester) async {
    await TvDetectionService.getInstance();
    TvDetectionService.setForceTVSync(true);
    expect(PlatformDetector.isTV(), isTrue);

    await _pumpBasicRail(tester);

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.tvCollapsedWidth);
    expect(_railSurfaceOpacity(tester).opacity, 0.0);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(799, 599));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rail));
    await tester.pumpAndSettle();

    expect(tester.getSize(rail).width, SideNavigationRailState.expandedWidth);
    expect(_railSurfaceOpacity(tester).opacity, 1.0);

    await gesture.moveTo(tester.getBottomRight(rail) + const Offset(100, -10));
    await tester.pumpAndSettle();

    expect(tester.getSize(rail).width, SideNavigationRailState.tvCollapsedWidth);
    expect(_railSurfaceOpacity(tester).opacity, 0.0);
  });

  /// The surface fade must not outrun the width morph: a shorter fade would
  /// leave a fully grown, fully transparent panel over the content part-way
  /// through the collapse — the #2079 symptom, briefly.
  testWidgets('TV panel keeps a surface for the whole collapse', (tester) async {
    await TvDetectionService.getInstance();
    TvDetectionService.setForceTVSync(true);

    await _pumpBasicRail(tester);

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(799, 599));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(rail));
    await tester.pumpAndSettle();

    final surface = _railSurfaceOpacity(tester);
    expect(surface.duration, SideNavigationRailState.expandDuration);
    expect(surface.curve, SideNavigationRailState.expandCurve);
  });

  testWidgets('TV always-open rail stays transparent', (tester) async {
    await TvDetectionService.getInstance();
    TvDetectionService.setForceTVSync(true);

    await _pumpBasicRail(tester, alwaysExpanded: true);

    final rail = find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(AnimatedContainer)).first;
    expect(tester.getSize(rail).width, SideNavigationRailState.expandedWidth);
    expect(_railSurfaceOpacity(tester).opacity, 0.0);
  });

  group('Apple TV rail carries the home top bar', () {
    setUp(() => TvDetectionService.debugSetAppleTVOverride(true));
    tearDown(() => TvDetectionService.debugSetAppleTVOverride(null));

    testWidgets('lists account, tabs, top bar actions and Settings top to bottom; D-pad walks the same order', (
      tester,
    ) async {
      final topBar = await _TopBarProviders.create();
      final sideNavKey = GlobalKey<SideNavigationRailState>();
      NavigationTabId? selectedTab;
      await SettingsService.getInstance();
      await SettingsService.instance.write(SettingsService.librariesSectionExpanded, false);
      await _pumpBasicRail(
        tester,
        sideNavKey: sideNavKey,
        libraries: _twoServerLibraries(withMusic: true),
        isSidebarFocused: true,
        alwaysExpanded: true,
        catalogSources: _FakeCatalogSourcesProvider(),
        topBar: topBar,
        onDestinationSelected: (tab) => selectedTab = tab,
      );

      final order = [
        _TopBarProviders.activeName,
        t.common.home,
        t.common.search,
        t.libraries.groupings.movies,
        t.libraries.groupings.shows,
        t.navigation.libraries,
        t.navigation.explore,
        t.watchTogether.title,
        t.companionRemote.title,
        t.common.refresh,
        t.common.settings,
      ];
      expect(_railItemLabelsTopToBottom(tester), order);
      expect(_railItem(t.navigation.downloads), findsNothing);

      sideNavKey.currentState!.focusActiveItem(targetKey: SideNavigationRailState.accountFocusKey);
      await tester.pumpAndSettle();
      final walked = [_focusedRailItemLabel(tester)];
      for (var i = 1; i < order.length; i++) {
        await _press(tester, LogicalKeyboardKey.arrowDown);
        walked.add(_focusedRailItemLabel(tester));
      }
      expect(walked, order);

      await _press(tester, LogicalKeyboardKey.enter);
      expect(selectedTab, NavigationTabId.settings);
    });

    testWidgets('with only movie and TV libraries the rail has no Libraries item', (tester) async {
      await _pumpBasicRail(tester, libraries: _twoServerLibraries(), alwaysExpanded: true);

      expect(_railItemLabelsTopToBottom(tester), [
        t.profiles.sectionTitle,
        t.common.home,
        t.common.search,
        t.libraries.groupings.movies,
        t.libraries.groupings.shows,
        t.watchTogether.title,
        t.companionRemote.title,
        t.common.refresh,
        t.common.settings,
      ]);
      expect(_railItem(t.navigation.libraries), findsNothing);
    });

    testWidgets('unmerged movie and show libraries are root items too, in library order', (tester) async {
      await _pumpBasicRail(
        tester,
        libraries: [
          _library(
            id: 'series',
            title: 'Series',
            serverId: ServerId('server-a'),
            serverName: 'server-a',
            kind: MediaKind.show,
          ),
          _library(id: 'films', title: 'Films', serverId: ServerId('server-a'), serverName: 'server-a'),
          _library(id: 'films', title: 'Films', serverId: ServerId('server-b'), serverName: 'server-b'),
        ],
        alwaysExpanded: true,
      );

      expect(_railItemLabelsTopToBottom(tester).sublist(2, 6), [
        t.common.search,
        'Series',
        t.libraries.groupings.movies,
        t.watchTogether.title,
      ]);
      expect(_railItem(t.navigation.libraries), findsNothing);
    });

    testWidgets('a Music library sits alone under Libraries, after TV Shows', (tester) async {
      await _pumpBasicRail(tester, libraries: _twoServerLibraries(withMusic: true), alwaysExpanded: true);

      final shows = tester.getRect(_railItem(t.libraries.groupings.shows));
      final libraries = tester.getRect(_railItem(t.navigation.libraries));
      final music = tester.getRect(find.widgetWithText(NavigationRailItem, 'Tunes'));
      final watchTogether = tester.getRect(_railItem(t.watchTogether.title));
      expect(libraries.top, greaterThan(shows.bottom));
      expect(music.top, greaterThan(libraries.bottom));
      expect(watchTogether.top, greaterThan(music.bottom));
      final underLibraries = find.byWidgetPredicate((w) => w is NavigationRailItem && w.collapsedLabel == null);
      expect(underLibraries, findsOneWidget, reason: 'Movies and TV Shows are root items, not Libraries rows');
    });

    testWidgets('Select on Movies opens the merged Movies library, which the rail then highlights', (tester) async {
      final libraries = _twoServerLibraries(withMusic: true);
      final moviesKey = _mergedKey(libraries, MediaKind.movie);
      String? opened;
      await _pumpBasicRail(
        tester,
        libraries: libraries,
        isSidebarFocused: true,
        onLibrarySelected: (key) => opened = key,
      );

      tester.widget<NavigationRailItem>(_railItem(t.libraries.groupings.movies)).focusNode.requestFocus();
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.enter);
      expect(opened, moviesKey);

      final sideNavKey = GlobalKey<SideNavigationRailState>();
      await _pumpBasicRail(
        tester,
        sideNavKey: sideNavKey,
        selectedTab: NavigationTabId.libraries,
        selectedLibraryKey: moviesKey,
        libraries: libraries,
        isSidebarFocused: true,
      );
      bool selected(String label) => tester.widget<NavigationRailItem>(_railItem(label)).isSelected;
      expect(selected(t.libraries.groupings.movies), isTrue);
      expect(selected(t.libraries.groupings.shows), isFalse);
      expect(selected(t.navigation.libraries), isFalse);

      sideNavKey.currentState!.focusActiveItem();
      await tester.pumpAndSettle();
      expect(_focusedRailItemLabel(tester), t.libraries.groupings.movies);
    });

    testWidgets('the collapsed rail shows one icon each for Movies and TV Shows', (tester) async {
      await _pumpBasicRail(tester, libraries: _twoServerLibraries());

      final rail = find.byType(SideNavigationRail);
      expect(tester.getSize(rail).width, SideNavigationRailState.tvCollapsedWidth);
      for (final (label, icon) in [
        (t.libraries.groupings.movies, Symbols.movie_rounded),
        (t.libraries.groupings.shows, Symbols.tv_rounded),
      ]) {
        expect(find.descendant(of: rail, matching: find.byIcon(icon)), findsOneWidget);
        final glyph = find.descendant(of: _railItem(label), matching: find.byIcon(icon));
        expect(tester.getSize(glyph).height, greaterThan(0));
      }
    });

    testWidgets('account item shows the active user avatar and Select opens the picker', (tester) async {
      final topBar = await _TopBarProviders.create();
      final sideNavKey = GlobalKey<SideNavigationRailState>();
      await _pumpBasicRail(tester, sideNavKey: sideNavKey, isSidebarFocused: true, topBar: topBar);

      final avatar = tester.widget<ProfileAvatar>(
        find.descendant(of: _railItem(_TopBarProviders.activeName), matching: find.byType(ProfileAvatar)),
      );
      expect(avatar.profile?.id, 'parent');

      sideNavKey.currentState!.focusActiveItem(targetKey: SideNavigationRailState.accountFocusKey);
      await tester.pumpAndSettle();
      await _press(tester, LogicalKeyboardKey.enter);

      expect(find.byType(ProfileSwitchScreen), findsOneWidget);
    });

    testWidgets('Refresh, Watch Together and Companion Remote do what their top bar buttons did', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final topBar = await _TopBarProviders.create();
      var refreshes = 0;
      await _pumpBasicRail(tester, alwaysExpanded: true, topBar: topBar, onRefresh: () => refreshes++);

      await tester.tap(_railItem(t.common.refresh));
      await tester.pumpAndSettle();
      expect(refreshes, 1);

      await tester.tap(_railItem(t.watchTogether.title));
      await tester.pumpAndSettle();
      expect(find.byType(WatchTogetherScreen), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();

      await tester.tap(_railItem(t.companionRemote.title));
      await tester.pumpAndSettle();
      expect(find.byType(RemoteSessionDialog), findsOneWidget, reason: 'Apple TV hosts the companion remote session');
    });

    testWidgets('the offline glyph sits just above Settings, which is pinned at the foot', (tester) async {
      final offline = _ServerClient('server-b');
      final servers = testMultiServer(clients: [_ServerClient('server-a'), offline], offline: [offline]);
      await _pumpBasicRail(tester, servers: servers.provider, height: 600);

      expect(_railItemLabelsTopToBottom(tester).last, t.common.settings);
      final glyph = tester.getRect(_offlineGlyph);
      final refresh = tester.getRect(_railItem(t.common.refresh));
      final settings = tester.getRect(_railItem(t.common.settings));
      final railBottom = tester.getBottomLeft(find.byType(SideNavigationRail)).dy;
      expect(glyph.top, greaterThan(refresh.bottom));
      expect(glyph.bottom, lessThanOrEqualTo(settings.top));
      expect(settings.top - glyph.bottom, lessThan(16));
      expect(railBottom - settings.bottom, lessThan(48));
      expect(settings.top - refresh.bottom, greaterThan(100), reason: 'Settings is pinned, not the next list row');
    });
  });

  testWidgets('other TV rails keep their items without the top bar actions', (tester) async {
    await _forceNonAppleTv();
    expect(PlatformDetector.isTV() && !PlatformDetector.isAppleTV(), isTrue);

    await _pumpBasicRail(
      tester,
      libraries: _twoServerLibraries(withMusic: true),
      alwaysExpanded: true,
      catalogSources: _FakeCatalogSourcesProvider(),
    );

    expect(_railItemLabelsTopToBottom(tester), [
      t.common.home,
      t.navigation.libraries,
      t.navigation.explore,
      t.common.search,
      t.navigation.downloads,
      t.common.settings,
    ]);
  });

  testWidgets('D-pad down from a hidden server header focuses that hidden server library', (tester) async {
    await SettingsService.getInstance();

    final visibleServerALibrary = _library(
      id: '1',
      title: 'Visible Server A',
      serverId: ServerId('server-a'),
      serverName: 'Server A',
    );
    final hiddenServerALibrary = _library(
      id: '2',
      title: 'Hidden Server A',
      serverId: ServerId('server-a'),
      serverName: 'Server A',
    );
    final visibleServerBLibrary = _library(
      id: '1',
      title: 'Visible Server B',
      serverId: ServerId('server-b'),
      serverName: 'Server B',
    );

    final librariesProvider = LibrariesProvider();
    await librariesProvider.updateLibraryOrder([visibleServerALibrary, hiddenServerALibrary, visibleServerBLibrary]);
    addTearDown(librariesProvider.dispose);

    final hiddenLibrariesProvider = HiddenLibrariesProvider();
    await hiddenLibrariesProvider.ensureInitialized();
    await hiddenLibrariesProvider.hideLibrary(hiddenServerALibrary.globalKey);
    addTearDown(hiddenLibrariesProvider.dispose);

    final manager = MultiServerManager();
    final multiServerProvider = testMultiServerProvider(manager);
    addTearDown(multiServerProvider.dispose);

    final sideNavKey = GlobalKey<SideNavigationRailState>();
    var selectedLibraryKey = '';

    await tester.pumpWidget(
      TranslationProvider(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<LibrariesProvider>.value(value: librariesProvider),
            ChangeNotifierProvider<HiddenLibrariesProvider>.value(value: hiddenLibrariesProvider),
            ChangeNotifierProvider<MultiServerProvider>.value(value: multiServerProvider),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [testMonoTokens]),
            home: Scaffold(
              body: SideNavigationRail(
                key: sideNavKey,
                selectedTab: NavigationTabId.discover,
                isSidebarFocused: true,
                alwaysExpanded: true,
                onDestinationSelected: (_) {},
                onLibrarySelected: (key) => selectedLibraryKey = key,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    sideNavKey.currentState!.focusActiveItem();
    await tester.pumpAndSettle();

    // Home -> Libraries -> Server A header -> visible A -> Server B header -> visible B -> Hidden Libraries.
    for (var i = 0; i < 6; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    await _press(tester, LogicalKeyboardKey.enter);

    // Hidden Libraries -> hidden Server A header -> hidden Server A library.
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.enter);

    expect(selectedLibraryKey, hiddenServerALibrary.globalKey);
  });

  testWidgets('rail item focus repaints locally without rebuilding its parent', (tester) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var parentBuilds = 0;

    await tester.pumpWidget(
      InputModeTracker(
        child: MaterialApp(
          theme: ThemeData(extensions: const [testMonoTokens]),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                parentBuilds++;
                return NavigationRailItem(
                  icon: Symbols.home_rounded,
                  label: const Text('Home'),
                  isSelected: false,
                  onTap: () {},
                  focusNode: focusNode,
                );
              },
            ),
          ),
        ),
      ),
    );

    final item = find.byType(NavigationRailItem);
    expect(_railItemDecoration(tester, item)?.color, isNull);
    expect(parentBuilds, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    focusNode.requestFocus();
    await tester.pump();

    expect(focusNode.hasFocus, isTrue);
    expect(_railItemDecoration(tester, item)?.color, isNotNull);
    expect(parentBuilds, 1);
  });

  group('offline source glyph', () {
    testWidgets('non-Apple TV rail shows a dimmed glyph at its foot while a server is unreachable', (tester) async {
      await _forceNonAppleTv();
      final servers = testMultiServer(clients: [_ServerClient('server-a'), _ServerClient('server-b')]);

      await _pumpBasicRail(tester, servers: servers.provider, height: 600);
      expect(_offlineGlyph, findsNothing);

      servers.manager.updateServerStatus(ServerId('server-b'), false);
      await tester.pumpAndSettle();

      expect(_offlineGlyph, findsOneWidget);
      final glyph = tester.widget<AppIcon>(find.ancestor(of: _offlineGlyph, matching: find.byType(AppIcon)));
      expect(glyph.color!.a, closeTo(0.35, 0.01));
      final lastItemBottom = tester.getBottomLeft(find.byType(NavigationRailItem).last).dy;
      final railBottom = tester.getBottomLeft(find.byType(SideNavigationRail)).dy;
      final glyphRect = tester.getRect(_offlineGlyph);
      expect(glyphRect.top, greaterThan(lastItemBottom));
      expect(railBottom - glyphRect.bottom, lessThan(48));
      final railLeft = tester.getTopLeft(find.byType(SideNavigationRail)).dx;
      expect(glyphRect.center.dx - railLeft, closeTo(SideNavigationRailState.tvCollapsedWidth / 2, 0.1));

      servers.manager.updateServerStatus(ServerId('server-b'), true);
      await tester.pumpAndSettle();

      expect(_offlineGlyph, findsNothing);
    });

    testWidgets('TV rail shows the glyph for an expected server that never connected', (tester) async {
      TvDetectionService.debugSetAppleTVOverride(true);
      addTearDown(() => TvDetectionService.debugSetAppleTVOverride(null));
      final servers = testMultiServer(clients: [_ServerClient('server-a')]);

      await _pumpBasicRail(tester, servers: servers.provider);
      expect(_offlineGlyph, findsNothing);

      servers.provider.setExpectedVisibleServerIds({'server-a', 'server-b'});
      await tester.pumpAndSettle();

      expect(_offlineGlyph, findsOneWidget);
    });

    testWidgets('glyph is not focusable and carries no label or tooltip', (tester) async {
      TvDetectionService.debugSetAppleTVOverride(true);
      addTearDown(() => TvDetectionService.debugSetAppleTVOverride(null));
      final offline = _ServerClient('server-b');
      final servers = testMultiServer(clients: [_ServerClient('server-a'), offline], offline: [offline]);

      await _pumpBasicRail(tester, servers: servers.provider);

      expect(_offlineGlyph, findsOneWidget);
      final glyph = tester.widget<AppIcon>(find.ancestor(of: _offlineGlyph, matching: find.byType(AppIcon)));
      expect(glyph.semanticLabel, isNull);
      expect(find.ancestor(of: _offlineGlyph, matching: find.byType(Tooltip)), findsNothing);
      expect(find.ancestor(of: _offlineGlyph, matching: find.byType(NavigationRailItem)), findsNothing);
      final focusAncestors = tester.widgetList<Focus>(
        find.ancestor(
          of: _offlineGlyph,
          matching: find.descendant(of: find.byType(SideNavigationRail), matching: find.byType(Focus)),
        ),
      );
      expect(focusAncestors.every((focus) => focus.canRequestFocus == false), isTrue);
    });

    testWidgets('non-TV rail never shows the glyph', (tester) async {
      final offline = _ServerClient('server-b');
      final servers = testMultiServer(clients: [_ServerClient('server-a'), offline], offline: [offline]);

      await _pumpBasicRail(tester, servers: servers.provider);

      expect(_offlineGlyph, findsNothing);
    });
  });
}
