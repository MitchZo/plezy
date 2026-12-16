/// Adding channels from a channel file: what each one found on this TV's
/// servers, and which to add.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/strings.g.dart';
import '../../utils/app_logger.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_share.dart';
import '../channel_share_service.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

class ImportChannelsScreen extends StatefulWidget {
  const ImportChannelsScreen({super.key, required this.file});

  final ChannelFile file;

  @override
  State<ImportChannelsScreen> createState() => _ImportChannelsScreenState();
}

class _ImportChannelsScreenState extends State<ImportChannelsScreen> {
  List<ImportedChannel>? _matched;
  final Set<int> _skipped = {};
  bool _failed = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_match());
  }

  Future<void> _match() async {
    try {
      final matched = await matchChannelFileHere(context.read<VirtualChannelsProvider>(), widget.file);
      if (!mounted) return;
      setState(() {
        _matched = matched;
        // A channel with nothing found would be empty: leave it unticked.
        for (var i = 0; i < matched.length; i++) {
          if (matched[i].found == 0) _skipped.add(i);
        }
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: could not match a channel file', error: e, stackTrace: st);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _add() async {
    final matched = _matched;
    if (matched == null || _saving) return;
    final provider = context.read<VirtualChannelsProvider>();
    final chosen = [
      for (var i = 0; i < matched.length; i++)
        if (!_skipped.contains(i)) matched[i].channel,
    ];
    if (chosen.isEmpty) return;
    setState(() => _saving = true);
    try {
      final numbered = numberImported(chosen, provider.channels.map((c) => c.number));
      await addImportedChannels(provider, numbered);
      if (!mounted) return;
      showSuccessSnackBar(context, t.virtualChannels.importDone(n: numbered.length));
      Navigator.of(context).pop();
    } catch (e, st) {
      appLogger.w('Virtual channels: could not add imported channels', error: e, stackTrace: st);
      if (mounted) {
        setState(() => _saving = false);
        showErrorSnackBar(context, t.virtualChannels.couldNotSave);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final matched = _matched;
    final provider = context.watch<VirtualChannelsProvider>();
    final taken = {for (final c in provider.channels) c.number};
    final Widget body;
    if (_failed) {
      body = Center(child: Text(vc.importFailed));
    } else if (matched == null) {
      body = Center(
        child: Column(
          mainAxisSize: .min,
          children: [const CircularProgressIndicator(), const SizedBox(height: 16), Text(vc.importMatching)],
        ),
      );
    } else {
      final count = matched.length - _skipped.length;
      // Numbers as they will be saved, for the chosen channels.
      final numbers = numberImported([
        for (var i = 0; i < matched.length; i++)
          if (!_skipped.contains(i)) matched[i].channel,
      ], taken);
      var next = 0;
      body = ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          SettingRow(
            icon: Symbols.add_rounded,
            title: count == 0 ? vc.importNone : vc.importAdd(n: count),
            emphasized: count > 0,
            autofocus: true,
            onSelect: () => unawaited(_add()),
          ),
          SectionLabel(vc.importInFile),
          for (var i = 0; i < matched.length; i++)
            () {
              final item = matched[i];
              final skipped = _skipped.contains(i);
              final number = skipped ? item.channel.number : numbers[next++].number;
              return SettingRow(
                icon: skipped ? Symbols.check_box_outline_blank_rounded : Symbols.check_box_rounded,
                title: number == item.channel.number
                    ? '${item.channel.number}  ${item.channel.name}'
                    : '${item.channel.number} → $number  ${item.channel.name}',
                subtitle: vc.importTitles(n: item.found),
                value: skipped ? vc.importSkip : vc.importWillAdd,
                onSelect: () => setState(() {
                  if (!_skipped.remove(i)) _skipped.add(i);
                }),
              );
            }(),
        ],
      );
    }
    return EditorPage(title: vc.importTitle, body: body);
  }
}
