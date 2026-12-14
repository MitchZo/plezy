import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_text_field.dart';
import '../../focus/focusable_wrapper.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../virtual_channels_provider.dart';

/// Lists every show on the connected servers, with a filter field, and
/// returns the one selected.
class ShowPickerScreen extends StatefulWidget {
  const ShowPickerScreen({super.key});

  @override
  State<ShowPickerScreen> createState() => _ShowPickerScreenState();
}

class _ShowPickerScreenState extends State<ShowPickerScreen> {
  final _filter = TextEditingController();
  List<MediaItem>? _shows;
  String? _error;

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
      if (mounted) setState(() => _shows = shows);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not list shows', error: e, stackTrace: st);
      if (mounted) setState(() => _error = 'Could not load your shows.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final shows = _shows;
    final query = _filter.text.trim().toLowerCase();
    final visible = shows == null
        ? const <MediaItem>[]
        : [
            for (final show in shows)
              if (query.isEmpty || show.displayTitle.toLowerCase().contains(query)) show,
          ];
    final servers = {for (final show in shows ?? const <MediaItem>[]) show.serverName};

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
          Expanded(
            child: switch ((shows, _error)) {
              (_, final String error) => Center(child: Text(error)),
              (null, _) => const Center(child: CircularProgressIndicator()),
              _ when visible.isEmpty => const Center(child: Text('No matching shows')),
              _ => ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final show = visible[index];
                  final detail = [
                    if (show.year != null) '${show.year}',
                    if (servers.length > 1 && show.serverName != null) show.serverName!,
                  ].join(' · ');
                  return FocusableWrapper(
                    autoScroll: true,
                    useBackgroundFocus: true,
                    disableScale: true,
                    onSelect: () => Navigator.of(context).pop(show),
                    semanticLabel: show.displayTitle,
                    child: InkWell(
                      canRequestFocus: false,
                      onTap: () => Navigator.of(context).pop(show),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                show.displayTitle,
                                style: Theme.of(context).textTheme.bodyLarge,
                                maxLines: 1,
                                overflow: .ellipsis,
                              ),
                            ),
                            if (detail.isNotEmpty)
                              Text(
                                detail,
                                style: Theme.of(
                                  context,
                                ).textTheme.bodyMedium?.copyWith(color: tokens(context).textMuted),
                              ),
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
