import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../focus/focusable_wrapper.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../virtual_channel.dart';
import '../virtual_channel_store.dart';
import '../virtual_channels_provider.dart';
import 'show_picker_screen.dart';

/// Genres offered for movie channels. Plex, Jellyfin and Emby use these names.
const movieGenres = [
  'Action',
  'Adventure',
  'Animation',
  'Comedy',
  'Crime',
  'Documentary',
  'Drama',
  'Family',
  'Fantasy',
  'History',
  'Horror',
  'Music',
  'Mystery',
  'Romance',
  'Science Fiction',
  'Thriller',
  'War',
  'Western',
];

/// First years of the decades offered for movie channels.
const movieDecades = [1940, 1950, 1960, 1970, 1980, 1990, 2000, 2010, 2020];

enum _ContentKind { shows, movies }

/// Creates or edits a virtual channel: what it plays, in what order, and
/// whether it counts toward watch history. Blocks (time slots, marathons) on
/// an existing channel are kept as they are.
class ChannelEditorScreen extends StatefulWidget {
  const ChannelEditorScreen({super.key, this.channel});

  /// The channel to edit, or null for a new one.
  final VirtualChannel? channel;

  @override
  State<ChannelEditorScreen> createState() => _ChannelEditorScreenState();
}

class _ChannelEditorScreenState extends State<ChannelEditorScreen> {
  late String _name;
  late int _number;
  _ContentKind _kind = _ContentKind.shows;
  final List<ShowSource> _shows = [];
  final Set<String> _genres = {};
  int? _decade;

  /// Servers a movie channel draws from; empty for every server.
  final Set<String> _serverIds = {};
  PoolOrder _order = PoolOrder.shuffle;
  bool _countsTowardHistory = false;

  /// Sources this editor cannot show yet (e.g. show rules); kept on save.
  final List<PoolSource> _otherSources = [];

  String? _preview;
  int _previewGeneration = 0;
  Timer? _previewDebounce;

  bool get _isNew => widget.channel == null;

  @override
  void initState() {
    super.initState();
    final provider = context.read<VirtualChannelsProvider>();
    final channel = widget.channel;
    _name = channel?.name ?? '';
    _number = channel?.number ?? nextFreeChannelNumber(provider.channels);
    _countsTowardHistory = channel?.countsTowardHistory ?? false;
    if (channel != null) {
      _order = channel.lineup.order;
      for (final source in channel.lineup.sources) {
        switch (source) {
          case final ShowSource show:
            _shows.add(show);
          case MovieRuleSource(:final rule) when _shows.isEmpty:
            _kind = _ContentKind.movies;
            _genres.addAll(rule.genres);
            _decade = rule.yearFrom;
            _serverIds.addAll(rule.serverIds);
          default:
            _otherSources.add(source);
        }
      }
    }
    _schedulePreview();
  }

  @override
  void dispose() {
    _previewDebounce?.cancel();
    super.dispose();
  }

  ContentPool _pool() {
    final sources = <PoolSource>[
      if (_kind == _ContentKind.shows) ..._shows,
      if (_kind == _ContentKind.movies)
        MovieRuleSource(
          MovieRule(
            genres: _genres.toList(),
            yearFrom: _decade,
            yearTo: _decade == null ? null : _decade! + 9,
            serverIds: _serverIds.toList(),
          ),
        ),
      ..._otherSources,
    ];
    final order = _kind == _ContentKind.movies && _order == PoolOrder.alternateShows ? PoolOrder.shuffle : _order;
    return ContentPool(sources: sources, order: order);
  }

  void _update(VoidCallback change) {
    setState(change);
    _schedulePreview();
  }

  void _schedulePreview() {
    _previewDebounce?.cancel();
    _previewDebounce = Timer(const Duration(milliseconds: 400), () => unawaited(_loadPreview()));
  }

  Future<void> _loadPreview() async {
    final pool = _pool();
    final generation = ++_previewGeneration;
    if (pool.isEmpty) {
      setState(() => _preview = 'Nothing selected yet');
      return;
    }
    setState(() => _preview = 'Counting…');
    try {
      final items = await context.read<VirtualChannelsProvider>().preview(pool);
      if (!mounted || generation != _previewGeneration) return;
      final minutes = items.fold<int>(0, (sum, item) => sum + (item.durationMs ?? 0) ~/ 60000);
      final noun = _kind == _ContentKind.shows ? 'episodes' : 'movies';
      final hours = (minutes / 60).toStringAsFixed(minutes < 600 ? 1 : 0);
      setState(() => _preview = '${items.length} $noun · $hours h per loop');
    } catch (e, st) {
      appLogger.w('Virtual channels: preview failed', error: e, stackTrace: st);
      if (mounted && generation == _previewGeneration) setState(() => _preview = 'Could not count items');
    }
  }

  Future<void> _editName() async {
    final name = await showTextInputDialog(context, title: 'Channel name', labelText: 'Name', initialValue: _name);
    if (name != null) setState(() => _name = name.trim());
  }

  Future<void> _editNumber() async {
    final value = await showTextInputDialog(
      context,
      title: 'Channel number',
      labelText: 'Number',
      initialValue: '$_number',
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      validator: (v) => (int.tryParse(v) ?? 0) > 0 ? null : 'Enter a number above 0',
    );
    final number = int.tryParse(value ?? '');
    if (number != null) setState(() => _number = number);
  }

  Future<void> _addShow() async {
    final show = await Navigator.of(
      context,
    ).push<MediaItem>(MaterialPageRoute(builder: (_) => const ShowPickerScreen()));
    final serverId = show?.serverId;
    if (show == null || serverId == null) return;
    if (_shows.any((s) => s.serverId == serverId && s.showId == show.id)) return;
    _update(() => _shows.add(ShowSource(serverId: serverId, showId: show.id, title: show.displayTitle)));
  }

  Future<void> _chooseServers(List<({String id, String name})> servers) async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Servers',
      options: [for (final server in servers) (server.id, server.name)],
      selected: _serverIds.isEmpty ? {for (final server in servers) server.id} : _serverIds,
      multiple: true,
    );
    if (chosen == null) return;
    _update(() {
      _serverIds.clear();
      // Every server (or none) chosen means no restriction, so servers added
      // later are included too.
      if (chosen.length < servers.length) _serverIds.addAll(chosen);
    });
  }

  Future<void> _chooseGenres() async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Genres',
      options: [for (final g in movieGenres) (g, g)],
      selected: _genres,
      multiple: true,
    );
    if (chosen != null) {
      _update(() {
        _genres
          ..clear()
          ..addAll(chosen);
      });
    }
  }

  Future<void> _chooseDecade() async {
    final chosen = await showChoiceDialog<int>(
      context,
      title: 'Decade',
      options: [(0, 'Any'), for (final d in movieDecades) (d, _decadeLabel(d))],
      selected: {_decade ?? 0},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _decade = chosen.first == 0 ? null : chosen.first);
  }

  Future<void> _chooseOrder() async {
    final chosen = await showChoiceDialog<PoolOrder>(
      context,
      title: 'Order',
      options: [
        (PoolOrder.shuffle, _orderLabel(PoolOrder.shuffle)),
        (PoolOrder.inOrder, _orderLabel(PoolOrder.inOrder)),
        if (_kind == _ContentKind.shows) (PoolOrder.alternateShows, _orderLabel(PoolOrder.alternateShows)),
      ],
      selected: {_order},
    );
    if (chosen != null && chosen.isNotEmpty) _update(() => _order = chosen.first);
  }

  Future<void> _save() async {
    if (_name.isEmpty) {
      showErrorSnackBar(context, 'Give the channel a name first.');
      return;
    }
    final pool = _pool();
    if (pool.isEmpty) {
      showErrorSnackBar(context, _kind == _ContentKind.shows ? 'Add at least one show.' : 'Nothing to play yet.');
      return;
    }
    final provider = context.read<VirtualChannelsProvider>();
    final navigator = Navigator.of(context);
    final existing = widget.channel;
    final channel = existing == null
        ? VirtualChannel(
            id: const Uuid().v4(),
            number: _number,
            name: _name,
            lineup: pool,
            countsTowardHistory: _countsTowardHistory,
          )
        : existing.copyWith(number: _number, name: _name, lineup: pool, countsTowardHistory: _countsTowardHistory);
    await provider.save(channel);
    navigator.pop();
  }

  String _serversLabel(List<({String id, String name})> servers) {
    if (_serverIds.isEmpty) return 'All';
    final names = [
      for (final server in servers)
        if (_serverIds.contains(server.id)) server.name,
    ];
    final missing = _serverIds.length - names.length;
    return [...names, if (missing > 0) '$missing offline'].join(', ');
  }

  Future<void> _delete() async {
    final channel = widget.channel;
    if (channel == null) return;
    final confirmed = await showDeleteConfirmation(
      context,
      title: 'Delete ${channel.name}?',
      message: 'The channel and its schedule are removed. Your shows and movies are not touched.',
    );
    if (!confirmed || !mounted) return;
    final navigator = Navigator.of(context);
    await context.read<VirtualChannelsProvider>().remove(channel.id);
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final servers = context.read<VirtualChannelsProvider>().servers();
    final blocks = widget.channel?.blocks ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(_isNew ? 'New channel' : 'Edit channel')),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        children: [
          _SettingRow(title: 'Name', value: _name.isEmpty ? 'Not set' : _name, onSelect: _editName, autofocus: true),
          _SettingRow(title: 'Channel number', value: '$_number', onSelect: _editNumber),
          _SettingRow(
            title: 'Plays',
            value: _kind == _ContentKind.shows ? 'TV shows' : 'Movies',
            onSelect: () => _update(
              () => _kind = _kind == _ContentKind.shows ? _ContentKind.movies : _ContentKind.shows,
            ),
          ),
          if (_kind == _ContentKind.shows) ...[
            const _SectionLabel('Shows'),
            for (final show in _shows)
              _SettingRow(
                title: show.title,
                value: 'Remove',
                icon: Symbols.close_rounded,
                onSelect: () => _update(() => _shows.remove(show)),
              ),
            _SettingRow(title: 'Add a show', icon: Symbols.add_rounded, onSelect: _addShow),
          ] else ...[
            _SettingRow(
              title: 'Genres',
              value: _genres.isEmpty ? 'Any' : (_genres.toList()..sort()).join(', '),
              onSelect: _chooseGenres,
            ),
            _SettingRow(
              title: 'Decade',
              value: _decade == null ? 'Any' : _decadeLabel(_decade!),
              onSelect: _chooseDecade,
            ),
            if (servers.length > 1 || _serverIds.isNotEmpty)
              _SettingRow(
                title: 'Servers',
                value: _serversLabel(servers),
                onSelect: () => _chooseServers(servers),
              ),
          ],
          if (_otherSources.isNotEmpty)
            _SectionLabel('Also plays ${_otherSources.length} rule-based source(s) not editable here yet'),
          const _SectionLabel('Playback'),
          _SettingRow(title: 'Order', value: _orderLabel(_order), onSelect: _chooseOrder),
          _SettingRow(
            title: 'Count toward watch history',
            value: _countsTowardHistory ? 'On' : 'Off',
            onSelect: () => setState(() => _countsTowardHistory = !_countsTowardHistory),
          ),
          if (blocks.isNotEmpty) _SectionLabel('${blocks.length} scheduled block(s) kept as they are'),
          if (_preview != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                _preview!,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: tokens(context).textMuted),
              ),
            ),
          const SizedBox(height: 8),
          _SettingRow(title: 'Save channel', icon: Symbols.check_rounded, onSelect: _save, emphasized: true),
          if (!_isNew)
            _SettingRow(title: 'Delete channel', icon: Symbols.delete_rounded, onSelect: _delete, destructive: true),
        ],
      ),
    );
  }
}

String _decadeLabel(int decade) => decade >= 2000 ? '${decade}s' : "'${(decade % 100).toString().padLeft(2, '0')}s";

String _orderLabel(PoolOrder order) => switch (order) {
  PoolOrder.shuffle => 'Shuffle (every item once before repeats)',
  PoolOrder.inOrder => 'In order',
  PoolOrder.alternateShows => 'Shows take turns',
};

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
    child: Text(text, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: tokens(context).textMuted)),
  );
}

/// One focusable editor row: a title, an optional current value, and an
/// action on select.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.title,
    required this.onSelect,
    this.value,
    this.icon,
    this.autofocus = false,
    this.emphasized = false,
    this.destructive = false,
  });

  final String title;
  final String? value;
  final IconData? icon;
  final VoidCallback onSelect;
  final bool autofocus;
  final bool emphasized;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = destructive ? theme.colorScheme.error : null;
    return FocusableWrapper(
      autofocus: autofocus,
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      semanticLabel: value == null ? title : '$title, $value',
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              if (icon != null) ...[Icon(icon, color: color), const SizedBox(width: 12)],
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: color,
                    fontWeight: emphasized ? .w700 : .w500,
                  ),
                ),
              ),
              if (value != null)
                Flexible(
                  child: Text(
                    value!,
                    textAlign: .end,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(color: tokens(context).textMuted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A list of options in a dialog. Returns the chosen values (one, unless
/// [multiple]), or null when dismissed. With [multiple], a Done row confirms.
Future<Set<T>?> showChoiceDialog<T>(
  BuildContext context, {
  required String title,
  required List<(T, String)> options,
  required Set<T> selected,
  bool multiple = false,
}) {
  return showScopedDialog<Set<T>>(
    context: context,
    builder: (dialogContext) => _ChoiceDialog<T>(title: title, options: options, initial: selected, multiple: multiple),
  );
}

class _ChoiceDialog<T> extends StatefulWidget {
  const _ChoiceDialog({required this.title, required this.options, required this.initial, required this.multiple});

  final String title;
  final List<(T, String)> options;
  final Set<T> initial;
  final bool multiple;

  @override
  State<_ChoiceDialog<T>> createState() => _ChoiceDialogState<T>();
}

class _ChoiceDialogState<T> extends State<_ChoiceDialog<T>> {
  late final Set<T> _selected = {...widget.initial};

  void _toggle(T value) {
    if (!widget.multiple) {
      Navigator.of(context).pop({value});
      return;
    }
    setState(() => _selected.contains(value) ? _selected.remove(value) : _selected.add(value));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: .min,
            children: [
              for (final (index, (value, label)) in widget.options.indexed)
                _SettingRow(
                  title: label,
                  icon: _selected.contains(value) ? Symbols.check_rounded : null,
                  autofocus: index == 0,
                  onSelect: () => _toggle(value),
                ),
              if (widget.multiple)
                _SettingRow(
                  title: 'Done',
                  emphasized: true,
                  onSelect: () => Navigator.of(context).pop(_selected),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
