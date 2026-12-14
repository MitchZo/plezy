import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_text_field.dart';
import '../../focus/focusable_wrapper.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../lineup_resolver.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart' show showChoiceDialog;

/// Lists every show on the connected servers once, with a title filter and,
/// when there is more than one server, a server filter, and returns the copy
/// of the selected show to air.
///
/// With every server listed, the copy is chosen for the viewer: a local
/// server's, otherwise the best picture. With one server chosen in the
/// filter, its copy is used.
class ShowPickerScreen extends StatefulWidget {
  const ShowPickerScreen({super.key});

  @override
  State<ShowPickerScreen> createState() => _ShowPickerScreenState();
}

class _ShowPickerScreenState extends State<ShowPickerScreen> {
  final _filter = TextEditingController();

  /// Each show's copies, one per server, in title order.
  List<List<MediaItem>>? _shows;
  String? _error;

  /// The server to list shows from, or null for every server.
  String? _serverId;

  /// True while the copies of the chosen show are compared.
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
    try {
      final shows = await context.read<VirtualChannelsProvider>().allShows();
      final groups = <String, List<MediaItem>>{};
      for (final show in shows) {
        groups.putIfAbsent(sameTitleKey(show), () => []).add(show);
      }
      if (mounted) setState(() => _shows = groups.values.toList());
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list shows', error: e, stackTrace: st);
      if (mounted) setState(() => _error = 'Could not load your shows.');
    }
  }

  /// The servers the loaded shows come from: id to name, by name.
  Map<String, String> _servers() {
    final names = <String, String>{
      for (final copies in _shows ?? const <List<MediaItem>>[])
        for (final show in copies)
          if (show.serverId != null) show.serverId!: show.serverName ?? show.serverId!,
    };
    final ids = names.keys.toList()..sort((a, b) => names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase()));
    return {for (final id in ids) id: names[id]!};
  }

  Future<void> _chooseServer(Map<String, String> servers) async {
    final chosen = await showChoiceDialog<String>(
      context,
      title: 'Server',
      options: [('', 'All servers'), for (final MapEntry(:key, :value) in servers.entries) (key, value)],
      selected: {_serverId ?? ''},
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    setState(() => _serverId = chosen.first.isEmpty ? null : chosen.first);
  }

  Future<void> _select(List<MediaItem> copies, String? serverId) async {
    if (_choosing) return;
    final navigator = Navigator.of(context);
    if (serverId != null) {
      navigator.pop(copies.firstWhere((show) => show.serverId == serverId));
      return;
    }
    if (copies.length == 1) {
      navigator.pop(copies.single);
      return;
    }
    setState(() => _choosing = true);
    final provider = context.read<VirtualChannelsProvider>();
    final MediaItem chosen;
    try {
      chosen = await provider.preferredCopy(copies);
    } finally {
      if (mounted) setState(() => _choosing = false);
    }
    if (mounted) navigator.pop(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final shows = _shows;
    final query = _filter.text.trim().toLowerCase();
    final servers = _servers();
    final serverId = servers.containsKey(_serverId) ? _serverId : null;
    final visible = shows == null
        ? const <List<MediaItem>>[]
        : [
            for (final copies in shows)
              if ((serverId == null || copies.any((show) => show.serverId == serverId)) &&
                  (query.isEmpty || copies.first.displayTitle.toLowerCase().contains(query)))
                copies,
          ];
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;

    return Scaffold(
      appBar: AppBar(title: const Text('Add a show')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
            child: FocusableTextField(
              controller: _filter,
              decoration: const InputDecoration(labelText: 'Filter by title'),
            ),
          ),
          if (servers.length > 1)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: FocusableWrapper(
                useBackgroundFocus: true,
                disableScale: true,
                onSelect: () => _chooseServer(servers),
                semanticLabel: 'Server: ${serverId == null ? 'All servers' : servers[serverId]}',
                child: InkWell(
                  canRequestFocus: false,
                  onTap: () => _chooseServer(servers),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    child: Row(
                      children: [
                        Expanded(child: Text('Server', style: theme.textTheme.bodyLarge)),
                        Text(
                          serverId == null ? 'All servers' : servers[serverId]!,
                          style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_choosing) const LinearProgressIndicator(),
          Expanded(
            child: switch ((shows, _error)) {
              (_, final String error) => Center(child: Text(error)),
              (null, _) => const Center(child: CircularProgressIndicator()),
              _ when visible.isEmpty => const Center(child: Text('No matching shows')),
              _ => ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final copies = visible[index];
                  final show = copies.first;
                  final detail = [
                    if (show.year != null) '${show.year}',
                    if (serverId == null && copies.length > 1)
                      '${copies.length} servers'
                    else if (serverId == null && servers.length > 1 && show.serverName != null)
                      show.serverName!,
                  ].join(' · ');
                  return FocusableWrapper(
                    autoScroll: true,
                    useBackgroundFocus: true,
                    disableScale: true,
                    onSelect: () => _select(copies, serverId),
                    semanticLabel: show.displayTitle,
                    child: InkWell(
                      canRequestFocus: false,
                      onTap: () => _select(copies, serverId),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                show.displayTitle,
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
