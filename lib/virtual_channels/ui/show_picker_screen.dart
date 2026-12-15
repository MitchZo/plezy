import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_text_field.dart';
import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../lineup_resolver.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// Lists every show (or, with [movies], every movie) on the connected servers
/// once, with a title filter and, when there is more than one server, a
/// server filter. Selecting titles marks them; the Add row returns the copy
/// of each to air.
///
/// With every server listed, the copy is chosen for the viewer: a local
/// server's, otherwise the best picture. With one server chosen in the
/// filter, its copy is used.
class ShowPickerScreen extends StatefulWidget {
  const ShowPickerScreen({super.key, this.movies = false});

  /// Pick movies instead of shows.
  final bool movies;

  @override
  State<ShowPickerScreen> createState() => _ShowPickerScreenState();
}

class _ShowPickerScreenState extends State<ShowPickerScreen> {
  final _filter = TextEditingController();

  /// Each title's copies, one per server, in title order.
  List<List<MediaItem>>? _titles;
  String? _error;

  /// The server to list titles from, or null for every server.
  String? _serverId;

  /// Marked titles, by [sameTitleKey] of their first copy, in marking order.
  final Map<String, List<MediaItem>> _marked = {};

  /// True while the copies of the marked titles are compared.
  bool _choosing = false;


  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
    unawaited(_load());
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final provider = context.read<VirtualChannelsProvider>();
    try {
      final items = widget.movies ? await provider.allMovies() : await provider.allShows();
      final groups = <String, List<MediaItem>>{};
      for (final item in items) {
        groups.putIfAbsent(sameTitleKey(item), () => []).add(item);
      }
      if (mounted) setState(() => _titles = groups.values.toList());
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list titles', error: e, stackTrace: st);
      final error = widget.movies ? t.virtualChannels.couldNotLoadMovies : t.virtualChannels.couldNotLoadShows;
      if (mounted) setState(() => _error = error);
    }
  }

  /// The servers the loaded titles come from: id to name, by name.
  Map<String, String> _servers() {
    final names = <String, String>{
      for (final copies in _titles ?? const <List<MediaItem>>[])
        for (final item in copies)
          if (item.serverId != null) item.serverId!: item.serverName ?? item.serverId!,
    };
    final ids = names.keys.toList()..sort((a, b) => names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase()));
    return {for (final id in ids) id: names[id]!};
  }

  Future<void> _chooseServer(Map<String, String> servers) async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: t.virtualChannels.server,
      options: [('', t.virtualChannels.allServers), for (final MapEntry(:key, :value) in servers.entries) (key, value)],
      selected: {_serverId ?? ''},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    setState(() => _serverId = chosen.first.isEmpty ? null : chosen.first);
  }

  void _toggle(List<MediaItem> copies) {
    final key = sameTitleKey(copies.first);
    setState(() {
      if (_marked.remove(key) == null) _marked[key] = copies;
    });
  }

  /// Return the copy to air of every marked title.
  Future<void> _add(String? serverId) async {
    if (_choosing || _marked.isEmpty) return;
    final navigator = Navigator.of(context);
    final provider = context.read<VirtualChannelsProvider>();
    setState(() => _choosing = true);
    final chosen = <MediaItem>[];
    try {
      for (final copies in _marked.values) {
        final onServer = serverId == null ? null : copies.where((item) => item.serverId == serverId).firstOrNull;
        if (onServer != null) {
          chosen.add(onServer);
        } else if (copies.length == 1) {
          chosen.add(copies.single);
        } else if (widget.movies) {
          chosen.add(provider.preferredMovieCopy(copies));
        } else {
          chosen.add(await provider.preferredCopy(copies));
        }
      }
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
    if (mounted) navigator.pop(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final titles = _titles;
    final query = _filter.text.trim().toLowerCase();
    final servers = _servers();
    final serverId = servers.containsKey(_serverId) ? _serverId : null;
    final visible = titles == null
        ? const <List<MediaItem>>[]
        : [
            for (final copies in titles)
              if ((serverId == null || copies.any((item) => item.serverId == serverId)) &&
                  (query.isEmpty || copies.first.displayTitle.toLowerCase().contains(query)))
                copies,
          ];
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final count = _marked.length;

    return EditorPage(
      title: widget.movies ? t.virtualChannels.addMovies : t.virtualChannels.addShows,
      // Back adds what's marked, like the Add row; with nothing marked it
      // just closes.
      onBack: () {
        if (_choosing) return;
        if (_marked.isEmpty) {
          Navigator.of(context).pop();
        } else {
          unawaited(_add(serverId));
        }
      },
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
            child: FocusableTextField(
              controller: _filter,
              decoration: InputDecoration(labelText: t.virtualChannels.filterByTitle),
            ),
          ),
          if (servers.length > 1)
            _PickerRow(
              title: t.virtualChannels.server,
              value: serverId == null ? t.virtualChannels.allServers : servers[serverId]!,
              onSelect: () => _chooseServer(servers),
            ),
          if (count > 0)
            _PickerRow(
              title: widget.movies
                  ? t.virtualChannels.addCountMovies(n: count)
                  : t.virtualChannels.addCountShows(n: count),
              icon: Symbols.check_rounded,
              emphasized: true,
              onSelect: () => _add(serverId),
            ),
          if (_choosing) const LinearProgressIndicator(),
          Expanded(
            child: switch ((titles, _error)) {
              (_, final String error) => Center(child: Text(error)),
              (null, _) => const Center(child: CircularProgressIndicator()),
              _ when visible.isEmpty => Center(
                child: Text(widget.movies ? t.virtualChannels.noMatchingMovies : t.virtualChannels.noMatchingShows),
              ),
              _ => ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final copies = visible[index];
                  final item = copies.first;
                  final marked = _marked.containsKey(sameTitleKey(item));
                  final detail = [
                    if (item.year != null) '${item.year}',
                    if (serverId == null && copies.length > 1)
                      t.virtualChannels.serverCount(n: copies.length)
                    else if (serverId == null && servers.length > 1 && item.serverName != null)
                      item.serverName!,
                  ].join(' · ');
                  return FocusableWrapper(
                    autoScroll: true,
                    useBackgroundFocus: true,
                    disableScale: true,
                    onSelect: () => _toggle(copies),
                    semanticLabel: marked
                        ? t.virtualChannels.selectedSemantic(title: item.displayTitle)
                        : item.displayTitle,
                    child: InkWell(
                      canRequestFocus: false,
                      onTap: () => _toggle(copies),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 32,
                              child: marked ? Icon(Symbols.check_rounded, color: theme.colorScheme.primary) : null,
                            ),
                            Expanded(
                              child: Text(
                                item.displayTitle,
                                style: theme.textTheme.bodyLarge,
                                maxLines: 1,
                                overflow: .ellipsis,
                              ),
                            ),
                            if (detail.isNotEmpty)
                              Text(detail, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// A focusable row above the list: the server filter or the Add action.
class _PickerRow extends StatelessWidget {
  const _PickerRow({required this.title, required this.onSelect, this.value, this.icon, this.emphasized = false});

  final String title;
  final String? value;
  final IconData? icon;
  final bool emphasized;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = emphasized ? theme.colorScheme.primary : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: FocusableWrapper(
        useBackgroundFocus: true,
        disableScale: true,
        onSelect: onSelect,
        semanticLabel: value == null ? title : '$title: $value',
        child: InkWell(
          canRequestFocus: false,
          onTap: onSelect,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                if (icon != null) ...[Icon(icon, color: color), const SizedBox(width: 12)],
                Expanded(child: Text(title, style: theme.textTheme.bodyLarge?.copyWith(color: color))),
                if (value != null)
                  Text(value!, style: theme.textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
