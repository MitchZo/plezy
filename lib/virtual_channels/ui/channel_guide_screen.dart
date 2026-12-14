import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/formatters.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_launcher.dart';
import '../channel_schedule.dart';
import '../program_title.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';

/// How far ahead the guide shows.
const guideSpan = Duration(hours: 6);

/// The start of the guide: [now] rounded down to the half hour.
DateTime guideStart(DateTime now) {
  final local = now.toLocal();
  return DateTime(local.year, local.month, local.day, local.hour, local.minute < 30 ? 0 : 30);
}

/// Where a program sits in the guide: its offset from [from] and its width,
/// both in minutes, cut to the window `[from, to)`. Null when it lies
/// outside the window.
({int start, int length})? guideCell(ScheduledProgram program, DateTime from, DateTime to) {
  final start = program.start.isBefore(from) ? from : program.start;
  final end = program.end.isAfter(to) ? to : program.end;
  if (!end.isAfter(start)) return null;
  return (start: start.difference(from).inMinutes, length: end.difference(start).inMinutes);
}

/// A TV-style grid of what every channel airs over the next [guideSpan]:
/// channels down the side, half hours across the top. Selecting a program
/// airing now tunes to it; a later one says when it starts.
class ChannelGuideScreen extends StatefulWidget {
  const ChannelGuideScreen({super.key});

  @override
  State<ChannelGuideScreen> createState() => _ChannelGuideScreenState();
}

class _ChannelGuideScreenState extends State<ChannelGuideScreen> {
  static const _minuteWidth = 6.0;
  static const _rowHeight = 76.0;
  static const _labelWidth = 200.0;
  static const _headerHeight = 40.0;

  late DateTime _from = guideStart(DateTime.now());
  final Map<String, List<(ScheduledProgram, MediaItem)>> _programs = {};
  final Set<String> _loaded = {};
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // Keep the "now" marking and the window current while the guide is open.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      final start = guideStart(DateTime.now());
      if (start != _from) {
        _from = start;
        unawaited(_load());
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  DateTime get _to => _from.add(guideSpan);

  /// What [channel] airs in the window, once loaded.
  List<(ScheduledProgram, MediaItem)> _programsOn(VirtualChannel channel) => _programs[channel.id] ?? const [];

  Future<void> _load() async {
    final provider = context.read<VirtualChannelsProvider>();
    final from = _from;
    for (final channel in provider.channels) {
      try {
        final run = await provider.schedule(channel, until: from.add(guideSpan));
        if (!mounted || from != _from) return;
        setState(() {
          _programs[channel.id] = run == null ? const [] : run.guide(from, from.add(guideSpan));
          _loaded.add(channel.id);
        });
      } catch (e, st) {
        appLogger.w('Virtual channels: guide could not load ${channel.name}', error: e, stackTrace: st);
        if (mounted) setState(() => _loaded.add(channel.id));
      }
    }
  }

  Future<void> _select(VirtualChannel channel, ScheduledProgram program, MediaItem item) async {
    final now = DateTime.now();
    if (program.airsAt(now)) {
      final tuned = await tuneToChannel(context, channel);
      if (!tuned && mounted) showErrorSnackBar(context, t.virtualChannels.nothingOnNow(channel: channel.name));
      return;
    }
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final title = programTitle(item);
    final time = formatClockTime(program.start.toLocal(), is24Hour: is24Hour);
    final where = '${channel.number} ${channel.name}';
    showAppSnackBar(
      context,
      program.end.isAfter(now)
          ? t.virtualChannels.programStarts(title: title, time: time, channel: where)
          : t.virtualChannels.programAired(title: title, time: time, channel: where),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channels = context.watch<VirtualChannelsProvider>().channels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final width = guideSpan.inMinutes * _minuteWidth;
    final now = DateTime.now();

    return EditorPage(
      title: t.virtualChannels.channelGuide,
      body: channels.isEmpty
          ? Center(child: Text(t.virtualChannels.noChannelsYet))
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              child: Row(
                crossAxisAlignment: .start,
                children: [
                  // Channel names stay put while the times scroll sideways.
                  SizedBox(
                    width: _labelWidth,
                    child: Column(
                      children: [
                        const SizedBox(height: _headerHeight),
                        for (final channel in channels)
                          SizedBox(
                            height: _rowHeight,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${channel.number}  ${channel.name}',
                                maxLines: 2,
                                overflow: .ellipsis,
                                style: theme.textTheme.titleMedium?.copyWith(fontWeight: .w600),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: .horizontal,
                      child: SizedBox(
                        width: width,
                        child: Column(
                          crossAxisAlignment: .start,
                          children: [
                            SizedBox(
                              height: _headerHeight,
                              child: Stack(
                                children: [
                                  for (var m = 0; m < guideSpan.inMinutes; m += 30)
                                    Positioned(
                                      left: m * _minuteWidth,
                                      top: 8,
                                      child: Text(
                                        formatClockTime(_from.add(Duration(minutes: m)), is24Hour: is24Hour),
                                        style: theme.textTheme.labelLarge?.copyWith(color: muted),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            for (final channel in channels)
                              SizedBox(
                                height: _rowHeight,
                                child: _loaded.contains(channel.id)
                                    ? Stack(
                                        children: [
                                          for (final (program, item) in _programsOn(channel))
                                            if (guideCell(program, _from, _to) case final cell?)
                                              Positioned(
                                                left: cell.start * _minuteWidth,
                                                width: cell.length * _minuteWidth,
                                                top: 4,
                                                bottom: 4,
                                                child: _ProgramCell(
                                                  width: cell.length * _minuteWidth,
                                                  item: item,
                                                  program: program,
                                                  onAir: program.airsAt(now),
                                                  is24Hour: is24Hour,
                                                  onSelect: () => _select(channel, program, item),
                                                ),
                                              ),
                                        ],
                                      )
                                    : Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          t.virtualChannels.loading,
                                          style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                                        ),
                                      ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _ProgramCell extends StatelessWidget {
  const _ProgramCell({
    required this.width,
    required this.item,
    required this.program,
    required this.onAir,
    required this.is24Hour,
    required this.onSelect,
  });

  /// The cell's width in the grid; very short programs get no text.
  final double width;
  final MediaItem item;
  final ScheduledProgram program;
  final bool onAir;
  final bool is24Hour;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final title = programTitle(item);
    final time = formatClockTime(program.start.toLocal(), is24Hour: is24Hour);
    return Padding(
      padding: const EdgeInsets.only(right: 2),
      child: FocusableWrapper(
        autoScroll: true,
        useBackgroundFocus: true,
        disableScale: true,
        onSelect: onSelect,
        semanticLabel: onAir ? '$title, $time, ${t.virtualChannels.onNow}' : '$title, $time',
        child: InkWell(
          canRequestFocus: false,
          onTap: onSelect,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: onAir
                  ? theme.colorScheme.primary.withValues(alpha: 0.18)
                  : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: const BorderRadius.all(Radius.circular(6)),
            ),
            child: width < 48
                ? const SizedBox.expand()
                : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(
                crossAxisAlignment: .start,
                mainAxisAlignment: .center,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: .w600),
                  ),
                  Text(
                    onAir ? t.virtualChannels.onNow : time,
                    maxLines: 1,
                    overflow: .clip,
                    style: theme.textTheme.labelMedium?.copyWith(color: muted),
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
