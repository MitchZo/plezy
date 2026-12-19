/// On Demand: the movie and show libraries, browsed like the Libraries tab
/// but dressed as the cable box. Libraries down the left; the chosen one's
/// browser on the right.
library;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../mixins/refreshable.dart';
import '../../navigation/main_screen_scope.dart';
import '../../providers/hidden_libraries_provider.dart';
import '../../providers/libraries_provider.dart';
import '../../screens/libraries/libraries_screen.dart';
import '../../theme/mono_tokens.dart';
import 'default_focus.dart';
import 'ztv_style.dart';

class OnDemandScreen extends StatefulWidget {
  const OnDemandScreen({super.key});

  @override
  State<OnDemandScreen> createState() => _OnDemandScreenState();
}

class _OnDemandScreenState extends State<OnDemandScreen> {
  final _browser = GlobalKey();
  final Map<String, FocusNode> _rowFocus = {};
  String? _selected;

  static const _menuWidth = 260.0;

  @override
  void dispose() {
    for (final node in _rowFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusFor(String key) => _rowFocus.putIfAbsent(key, () => FocusNode(debugLabel: 'on_demand_$key'));

  /// The movie and show libraries, as the Libraries tab lists them.
  List<MediaLibrary> _libraries(BuildContext context) {
    final hidden = context.watch<HiddenLibrariesProvider>().hiddenLibraryKeys;
    return [
      for (final library in context.watch<LibrariesProvider>().libraries)
        if ((library.kind == MediaKind.movie || library.kind == MediaKind.show) &&
            !hidden.contains(library.globalKey))
          library,
    ];
  }

  void _open(MediaLibrary library) {
    final first = _selected == null;
    setState(() => _selected = library.globalKey);
    // Once the browser exists, point it at the library (before it picks a
    // default of its own).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final state = _browser.currentState;
      if (state case final LibraryLoadable browser) browser.loadLibraryByKey(library.globalKey);
      // Choosing another library moves focus into it; the first one opens
      // with focus still on the list.
      if (first) return;
      if (state case final FocusableTab browser) browser.focusActiveTabIfReady();
    });
  }

  /// Back or Left from the browser's tabs: to the library list.
  void _focusMenu() {
    final key = _selected;
    if (key != null) _focusFor(key).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final libraries = _libraries(context);
    final selected = libraries.where((l) => l.globalKey == _selected).firstOrNull;
    if (selected == null && libraries.isNotEmpty) {
      // Start on the first library.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selected == null) _open(libraries.first);
      });
    }
    final groupByServer = libraries.map((l) => l.serverId).toSet().length > 1;

    return Theme(
      data: ztvTheme(Theme.of(context)),
      // Always something focused, so Select and Back work from the start.
      child: DefaultFocus(
        child: Scaffold(
          backgroundColor: Ztv.navy,
          body: DecoratedBox(
            decoration: Ztv.background,
            child: SafeArea(
              child: Row(
                crossAxisAlignment: .stretch,
                children: [
                  SizedBox(
                    width: _menuWidth,
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(28, 28, 12, 28),
                        children: [
                          Row(
                            children: [
                              const ZtvBadge(),
                              const SizedBox(width: 10),
                              Text(
                                vc.onDemand.toUpperCase(),
                                style: Ztv.text(22, weight: FontWeight.w800, letterSpacing: 1.5),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          if (libraries.isEmpty)
                            Text(vc.onDemandEmpty, style: Ztv.text(16, color: Ztv.mist))
                          else
                            for (final library in libraries)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: _LibraryRow(
                                  library: library,
                                  showServer: groupByServer,
                                  selected: library.globalKey == _selected,
                                  focusNode: _focusFor(library.globalKey),
                                  autofocus: library == libraries.first,
                                  onSelect: () => _open(library),
                                ),
                              ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: selected == null
                        ? const SizedBox.shrink()
                        // The browser hands focus "to the sidebar" on Back and
                        // Left from its tabs: here, that is the library list.
                        : MainScreenFocusScope(
                            focusSidebar: _focusMenu,
                            sideNavigationWidth: 0,
                            selectLibrary: (key) {
                              final library = libraries.where((l) => l.globalKey == key).firstOrNull;
                              if (library != null) _open(library);
                            },
                            child: LibrariesScreen(key: _browser),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LibraryRow extends StatelessWidget {
  const _LibraryRow({
    required this.library,
    required this.showServer,
    required this.selected,
    required this.focusNode,
    required this.autofocus,
    required this.onSelect,
  });

  final MediaLibrary library;
  final bool showServer;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final server = library.serverName;
    return FocusableWrapper(
      focusNode: focusNode,
      autofocus: autofocus,
      disableScale: true,
      delegateFocusBorder: true,
      onSelect: onSelect,
      semanticLabel: library.title,
      child: GestureDetector(
        onTap: onSelect,
        child: ZtvBox(
          tone: selected ? ZtvTone.channel : ZtvTone.cell,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(
                library.kind == MediaKind.movie ? Symbols.movie_rounded : Symbols.tv_rounded,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  mainAxisSize: .min,
                  children: [
                    Text(
                      library.title.toUpperCase(),
                      maxLines: 1,
                      overflow: .ellipsis,
                      style: Ztv.text(17, weight: FontWeight.w700, letterSpacing: 0.5),
                    ),
                    if (showServer && server != null)
                      Text(server, maxLines: 1, overflow: .ellipsis, style: Ztv.text(13, color: Ztv.sky)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The app's theme dressed as the cable box: navy and indigo grounds, the
/// guide's yellow for focus and selection, Roboto Condensed type. Screens
/// that read colours and type from the theme (the library browser) take it on.
ThemeData ztvTheme(ThemeData base) {
  final scheme = base.colorScheme.copyWith(
    brightness: Brightness.dark,
    primary: Ztv.yellow,
    onPrimary: Ztv.navy,
    primaryContainer: Ztv.badgeBottom,
    onPrimaryContainer: Ztv.white,
    secondary: Ztv.sky,
    onSecondary: Ztv.navy,
    secondaryContainer: Ztv.channelBottom,
    onSecondaryContainer: Ztv.white,
    surface: Ztv.navy,
    onSurface: Ztv.white,
    onSurfaceVariant: Ztv.mist,
    surfaceContainerLowest: Ztv.ink,
    surfaceContainerLow: Ztv.indigo,
    surfaceContainer: Ztv.cellBottom,
    surfaceContainerHigh: Ztv.cellTop,
    surfaceContainerHighest: Ztv.channelBottom,
    outline: Ztv.cellLine,
    outlineVariant: Ztv.channelLine,
  );
  final mono = base.extension<MonoTokens>()?.copyWith(
    bg: Ztv.navy,
    surface: Ztv.cellTop,
    outline: Ztv.cellLine,
    text: Ztv.white,
    textMuted: Ztv.sky,
  );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Ztv.navy,
    cardColor: Ztv.cellTop,
    dividerColor: Ztv.cellLine,
    textTheme: base.textTheme.apply(fontFamily: Ztv.family, bodyColor: Ztv.white, displayColor: Ztv.white),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: Ztv.family),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: Colors.transparent,
      foregroundColor: Ztv.white,
      surfaceTintColor: Colors.transparent,
    ),
    extensions: [
      for (final extension in base.extensions.values)
        if (extension is! MonoTokens) extension,
      ?mono,
    ],
  );
}
