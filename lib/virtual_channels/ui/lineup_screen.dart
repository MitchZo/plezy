/// Everything a channel plays, organised: its shows A to Z (each by season)
/// and its movies, with any movie, episode or whole show taken off the
/// channel in one press, or put back.
///
/// Two columns, for a remote: the shows and movies on the left (moving onto
/// one lists it at once), its episodes or titles on the right. Right goes in,
/// Left and Back come out; Back from the left column keeps the changes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../seasons.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// What the lineup screen returns: what is taken off the channel.
typedef LineupChoices = ({List<String> leftOut, List<String> leftOutShows});

/// List [pool]'s movies and episodes; null when nothing changed.
Future<LineupChoices?> showLineup(BuildContext context, ContentPool pool) =>
    Navigator.of(context).push<LineupChoices>(MaterialPageRoute(builder: (_) => LineupScreen(pool: pool)));

class LineupScreen extends StatefulWidget {
  const LineupScreen({super.key, required this.pool});

  final ContentPool pool;

  @override
  State<LineupScreen> createState() => _LineupScreenState();
}

/// One show (its episodes by season) or the movies.
class _Group {
  _Group({required this.key, required this.title, required this.items, this.showKey});

  final String key;
  final String title;
  final List<MediaItem> items;

  /// The show key, for taking the whole show off; null for the movies.
  final String? showKey;
}

class _LineupScreenState extends State<LineupScreen> {
  List<_Group>? _groups;
  bool _failed = false;
  late final Set<String> _leftOut = {...widget.pool.leftOut};
  late final Set<String> _leftOutShows = {...widget.pool.leftOutShows};
  int _active = 0;
  final Map<String, FocusNode> _groupNodes = {};
  final _firstItem = FocusNode(debugLabel: 'lineup_first_item');
  final _itemsScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final node in _groupNodes.values) {
      node.dispose();
    }
    _firstItem.dispose();
    _itemsScroll.dispose();
    super.dispose();
  }

  FocusNode _nodeFor(String key) => _groupNodes.putIfAbsent(key, () => FocusNode(debugLabel: 'lineup_$key'));

  Future<void> _load() async {
    final provider = context.read<VirtualChannelsProvider>();
    try {
      final items = await provider.lineupOf(widget.pool);
      final shows = <String, List<MediaItem>>{};
      final movies = <MediaItem>[];
      final others = <MediaItem>[];
      for (final item in items) {
        if (item.kind == MediaKind.movie) {
          movies.add(item);
        } else if (showKeyOf(item) case final show?) {
          shows.putIfAbsent(show, () => []).add(item);
        } else {
          others.add(item);
        }
      }
      int byEpisode(MediaItem a, MediaItem b) {
        final season = (a.parentIndex ?? 0).compareTo(b.parentIndex ?? 0);
        return season != 0 ? season : (a.index ?? 0).compareTo(b.index ?? 0);
      }

      String sortTitle(MediaItem item) => (item.titleSort ?? item.displayTitle).toLowerCase();
      final groups = [
        for (final MapEntry(key: show, value: episodes) in shows.entries)
          _Group(
            key: 'show:$show',
            title: episodes.first.grandparentTitle ?? show,
            items: episodes..sort(byEpisode),
            showKey: show,
          ),
      ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      if (movies.isNotEmpty) {
        groups.add(
          _Group(
            key: 'movies',
            title: t.virtualChannels.lineupMovies,
            items: movies..sort((a, b) => sortTitle(a).compareTo(sortTitle(b))),
          ),
        );
      }
      if (others.isNotEmpty) {
        groups.add(_Group(key: 'others', title: t.virtualChannels.lineupOther, items: others));
      }
      if (mounted) setState(() => _groups = groups);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list the lineup', error: e, stackTrace: st);
      if (mounted) setState(() => _failed = true);
    }
  }

  bool _isOff(MediaItem item) {
    if (_leftOut.contains(leaveOutKey(item))) return true;
    final show = showKeyOf(item);
    return show != null && _leftOutShows.contains(show);
  }

  void _toggleItem(_Group group, MediaItem item) {
    // With the whole show off, its episodes come back with the show.
    if (group.showKey case final show? when _leftOutShows.contains(show)) return;
    final key = leaveOutKey(item);
    setState(() {
      if (!_leftOut.remove(key)) _leftOut.add(key);
    });
  }

  void _toggleShow(String show) => setState(() {
    if (!_leftOutShows.remove(show)) _leftOutShows.add(show);
  });

  void _activate(int index) {
    if (index == _active) return;
    setState(() => _active = index);
    if (_itemsScroll.hasClients) _itemsScroll.jumpTo(0);
  }

  void _focusItems() {
    if (_firstItem.context != null) {
      _firstItem.requestFocus();
    } else {
      if (_itemsScroll.hasClients) _itemsScroll.jumpTo(0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _firstItem.requestFocus();
      });
    }
  }

  void _focusGroups() {
    final groups = _groups;
    if (groups == null || groups.isEmpty) return;
    _nodeFor(groups[_active].key).requestFocus();
  }

  void _finish() {
    final changed =
        !_sameSet(_leftOut, widget.pool.leftOut) || !_sameSet(_leftOutShows, widget.pool.leftOutShows);
    Navigator.of(context).pop<LineupChoices>(
      changed ? (leftOut: [..._leftOut]..sort(), leftOutShows: [..._leftOutShows]..sort()) : null,
    );
  }

  static bool _sameSet(Set<String> a, List<String> b) => a.length == b.toSet().length && a.containsAll(b);

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final groups = _groups;
    final Widget body;
    if (_failed) {
      body = Center(child: Text(vc.couldNotLoadEpisodes));
    } else if (groups == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (groups.isEmpty) {
      body = Center(child: Text(vc.lineupEmpty));
    } else {
      final all = [for (final g in groups) ...g.items];
      final episodes = all.where((i) => i.kind != MediaKind.movie).length;
      final movies = all.length - episodes;
      final off = all.where(_isOff).length;
      final summary = [
        if (episodes > 0) vc.lineupEpisodes(n: episodes),
        if (movies > 0) vc.lineupMoviesCount(n: movies),
        if (off > 0) vc.lineupTakenOff(n: off),
      ].join(' · ');
      body = Column(
        crossAxisAlignment: .stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 10),
            child: Text(
              '$summary · ${vc.lineupHint}',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted),
            ),
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: .stretch,
              children: [
                SizedBox(width: 360, child: _groupColumn(groups)),
                const VerticalDivider(width: 1),
                Expanded(child: _itemColumn(groups[_active.clamp(0, groups.length - 1)])),
              ],
            ),
          ),
        ],
      );
    }
    return EditorPage(title: vc.lineupTitle, onBack: _finish, body: body);
  }

  Widget _groupColumn(List<_Group> groups) {
    final vc = t.virtualChannels;
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: groups.length,
      itemBuilder: (context, index) {
        final group = groups[index];
        final showOff = group.showKey != null && _leftOutShows.contains(group.showKey);
        final off = group.items.where(_isOff).length;
        return _Row(
          focusNode: _nodeFor(group.key),
          autofocus: index == 0,
          icon: group.showKey == null ? Symbols.movie_rounded : Symbols.tv_rounded,
          title: group.title,
          subtitle: showOff
              ? vc.lineupShowOff
              : off > 0
              ? vc.lineupTakenOff(n: off)
              : null,
          value: '${group.items.length}',
          dimmed: showOff,
          highlighted: index == _active,
          chevron: true,
          onFocus: () => _activate(index),
          onSelect: () {
            _activate(index);
            _focusItems();
          },
          onRight: () {
            _activate(index);
            _focusItems();
          },
          onBack: _finish,
        );
      },
    );
  }

  Widget _itemColumn(_Group group) {
    final vc = t.virtualChannels;
    final show = group.showKey;
    final showOff = show != null && _leftOutShows.contains(show);
    // Rows: for a show, the whole-show row, then each season's heading and
    // episodes; for movies, the titles.
    final rows = <Object>[
      if (show != null) _WholeShow(show),
      for (final (index, item) in group.items.indexed) ...[
        if (show != null && (index == 0 || group.items[index - 1].parentIndex != item.parentIndex))
          _SeasonHeading(item.parentIndex ?? 0),
        item,
      ],
    ];
    return ListView.builder(
      controller: _itemsScroll,
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        switch (row) {
          case _SeasonHeading(:final season):
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text(
                season == 0 ? vc.specials : vc.season(n: season),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: tokens(context).textMuted),
              ),
            );
          case _WholeShow(:final show):
            return _Row(
              focusNode: _firstItem,
              icon: showOff ? Symbols.add_circle_rounded : Symbols.remove_circle_rounded,
              title: showOff ? vc.lineupPutShowBack : vc.lineupTakeShowOff,
              subtitle: vc.lineupShowHint,
              emphasized: true,
              onSelect: () => _toggleShow(show),
              onLeft: _focusGroups,
              onBack: _focusGroups,
            );
          case final MediaItem item:
            final off = _isOff(item);
            final title = item.kind == MediaKind.movie
                ? [item.displayTitle, if (item.year != null) '(${item.year})'].join(' ')
                : [if (item.index != null) 'E${item.index}', item.title ?? ''].join('  ');
            return _Row(
              focusNode: show == null && index == 0 ? _firstItem : null,
              check: off ? _Check.off : _Check.on,
              title: title,
              subtitle: matchSnippet(item, around: 80),
              dimmed: off,
              onSelect: () => _toggleItem(group, item),
              onLeft: _focusGroups,
              onBack: _focusGroups,
            );
          default:
            return const SizedBox.shrink();
        }
      },
    );
  }
}

class _SeasonHeading {
  const _SeasonHeading(this.season);
  final int season;
}

class _WholeShow {
  const _WholeShow(this.show);
  final String show;
}

enum _Check { on, off }

/// One row of a column. [onFocus] runs when the highlight lands on it.
class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    required this.onSelect,
    this.focusNode,
    this.subtitle,
    this.value,
    this.icon,
    this.check,
    this.chevron = false,
    this.highlighted = false,
    this.emphasized = false,
    this.dimmed = false,
    this.autofocus = false,
    this.onFocus,
    this.onLeft,
    this.onRight,
    this.onBack,
  });

  final String title;
  final String? subtitle;
  final String? value;
  final IconData? icon;
  final _Check? check;
  final bool chevron;
  final bool highlighted;
  final bool emphasized;
  final bool dimmed;
  final bool autofocus;
  final FocusNode? focusNode;
  final VoidCallback onSelect;
  final VoidCallback? onFocus;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final primary = theme.colorScheme.primary;
    final leading = switch (check) {
      _Check.on => Icon(Symbols.check_box_rounded, color: primary, fill: 1),
      _Check.off => Icon(Symbols.check_box_outline_blank_rounded, color: muted),
      null => icon == null ? null : Icon(icon, color: emphasized ? primary : null),
    };
    final semantics = check == null
        ? title
        : check == _Check.on
        ? t.virtualChannels.selectedSemantic(title: title)
        : title;
    return FocusableWrapper(
      focusNode: focusNode,
      autofocus: autofocus,
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      onNavigateLeft: onLeft,
      onNavigateRight: onRight,
      onBack: onBack,
      onFocusChange: (focused) {
        if (focused) onFocus?.call();
      },
      semanticLabel: semantics,
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Container(
          color: highlighted ? primary.withValues(alpha: 0.10) : null,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Opacity(
            opacity: dimmed ? 0.55 : 1,
            child: Row(
              children: [
                if (leading != null) ...[leading, const SizedBox(width: 12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: .ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          fontWeight: emphasized ? .w600 : null,
                          color: emphasized ? primary : null,
                          decoration: dimmed && check != null ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      if (subtitle case final text? when text.isNotEmpty)
                        Text(
                          text,
                          maxLines: 1,
                          overflow: .ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(color: muted),
                        ),
                    ],
                  ),
                ),
                if (value case final text?) ...[
                  const SizedBox(width: 8),
                  Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
                ],
                if (chevron) ...[const SizedBox(width: 4), Icon(Symbols.chevron_right_rounded, color: muted)],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
