/// Special programming at a glance: a small week strip and summary row for
/// the channel editor, an overlap row, and the week schedule screen they
/// open, with every block drawn on its days and hours and overlaps flagged
/// with a fix.
library;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../block_overlaps.dart';
import '../block_times.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'block_editor_screen.dart';
import 'editor_widgets.dart';

const _slotFill = Color(0xFF16324F);
const _slotEdge = Color(0xFF5B9BD5);
const _marathonFill = Color(0xFF3B2559);
const _marathonEdge = Color(0xFFA78BFA);
const _overlapEdge = Color(0xFFF5B544);
const _overlapFill = Color(0xFF2B2110);
const _onBlock = Color(0xFFF2F2F3);
const _onBlockMuted = Color(0xFFC9CCD2);

Color _edgeOf(ChannelBlock block) => block is MarathonBlock ? _marathonEdge : _slotEdge;
Color _fillOf(ChannelBlock block) => block is MarathonBlock ? _marathonFill : _slotFill;

/// The overlaps of [blocks] given their [lengths] (by block id); blocks of
/// unknown length are not checked.
List<BlockOverlap> overlapsOf(List<ChannelBlock> blocks, Map<String, Duration> lengths) => findOverlaps(
  blockAirings([
    for (final block in blocks)
      if (lengths.containsKey(block.id)) block,
  ], (block) => lengths[block.id]),
);

/// When an overlap happens, for its row: "Sat · 9:00 AM – 10:00 AM".
String overlapWhen(BlockOverlap overlap, {required bool is24Hour}) {
  final date = overlap.date;
  final days = date == null
      ? weekdaysLabel(overlap.weekdays)
      : DateFormat.MMMEd(LocaleSettings.currentLocale.intlLocaleName).format(date);
  final from = startTimeLabel(overlap.fromMinute, is24Hour: is24Hour);
  final to = startTimeLabel(overlap.toMinute, is24Hour: is24Hour);
  return '$days · $from – $to';
}

/// A tiny week: seven day columns, midnight to midnight, each block a mark
/// on its day (amber where it overlaps another).
class WeekStrip extends StatelessWidget {
  const WeekStrip({super.key, required this.airings, this.overlapping = const {}});

  final List<BlockAiring> airings;

  /// Ids of blocks that overlap another.
  final Set<String> overlapping;

  static const _height = 72.0;

  @override
  Widget build(BuildContext context) {
    final muted = tokens(context).textMuted;
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: .min,
        children: [
          for (var day = DateTime.monday; day <= DateTime.sunday; day++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Column(
                mainAxisSize: .min,
                children: [
                  Text(weekdayName(day).characters.first, style: TextStyle(fontSize: 11, color: muted)),
                  const SizedBox(height: 4),
                  Container(
                    width: 22,
                    height: _height,
                    decoration: BoxDecoration(
                      color: muted.withValues(alpha: 0.18),
                      borderRadius: const BorderRadius.all(Radius.circular(4)),
                    ),
                    child: Stack(
                      children: [
                        for (final airing in airings)
                          if (airing.weekday == day)
                            Positioned(
                              left: 3,
                              right: 3,
                              top: airing.startMinute / (24 * 60) * _height,
                              height: ((airing.endMinute.clamp(0, 24 * 60) - airing.startMinute) / (24 * 60) * _height)
                                  .clamp(2.0, _height),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: overlapping.contains(airing.block.id)
                                      ? _overlapEdge
                                      : _edgeOf(airing.block),
                                  borderRadius: const BorderRadius.all(Radius.circular(2)),
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// The editor's special programming row when blocks are set: the week
/// strip, "Week schedule" and how many blocks; selecting opens the week
/// schedule.
class WeekScheduleRow extends StatelessWidget {
  const WeekScheduleRow({
    super.key,
    required this.blocks,
    required this.lengths,
    required this.onSelect,
  });

  final List<ChannelBlock> blocks;
  final Map<String, Duration> lengths;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final once = blocks.where((b) => b.recurrence.isOnce).length;
    final summary = vc.blocksSummary(weekly: blocks.length - once, once: once);
    final overlapping = {
      for (final o in overlapsOf(blocks, lengths)) ...[o.first.id, o.later.id],
    };
    return FocusableWrapper(
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      semanticLabel: '${vc.weekSchedule}, $summary, ${vc.viewAndEdit}',
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              WeekStrip(
                airings: blockAirings(blocks, (block) => lengths[block.id]),
                overlapping: overlapping,
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  children: [
                    Text(vc.weekSchedule, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: .w600)),
                    const SizedBox(height: 4),
                    Text(summary, style: theme.textTheme.bodyMedium?.copyWith(color: muted)),
                  ],
                ),
              ),
              Text(vc.viewAndEdit, style: theme.textTheme.bodyLarge?.copyWith(color: muted)),
            ],
          ),
        ),
      ),
    );
  }
}

/// An amber row saying blocks overlap, and when; selecting it opens the week
/// schedule, where each overlap has its fix.
class OverlapRow extends StatelessWidget {
  const OverlapRow({super.key, required this.overlaps, required this.onSelect});

  final List<BlockOverlap> overlaps;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final text = '${vc.overlapCount(n: overlaps.length)} · ${overlapWhen(overlaps.first, is24Hour: is24Hour)}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: FocusableWrapper(
        autoScroll: true,
        useBackgroundFocus: true,
        disableScale: true,
        onSelect: onSelect,
        semanticLabel: '$text, ${vc.fix}',
        child: InkWell(
          canRequestFocus: false,
          onTap: onSelect,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: _overlapFill,
              border: Border.all(color: _overlapEdge),
              borderRadius: const BorderRadius.all(Radius.circular(12)),
            ),
            child: Row(
              children: [
                const Icon(Symbols.warning_rounded, color: _overlapEdge),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(text, style: const TextStyle(color: _onBlock, fontSize: 16)),
                ),
                Text(vc.fix, style: const TextStyle(color: Color(0xFFF5D08A), fontSize: 16)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the week schedule for [blocks] of the channel [channelName]. It
/// edits a copy: the result is the new list (Back keeps the changes), or
/// null when nothing changed.
Future<List<ChannelBlock>?> showWeekSchedule(
  BuildContext context, {
  required String channelName,
  required List<ChannelBlock> blocks,
}) => Navigator.of(context).push<List<ChannelBlock>>(
  MaterialPageRoute(builder: (_) => WeekScheduleScreen(channelName: channelName, blocks: blocks)),
);

class WeekScheduleScreen extends StatefulWidget {
  const WeekScheduleScreen({super.key, required this.channelName, required this.blocks});

  final String channelName;
  final List<ChannelBlock> blocks;

  @override
  State<WeekScheduleScreen> createState() => _WeekScheduleScreenState();
}

class _WeekScheduleScreenState extends State<WeekScheduleScreen> {
  late final List<ChannelBlock> _blocks = List.of(widget.blocks);
  Map<String, Duration> _lengths = const {};
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _countLengths();
  }

  Future<void> _countLengths() async {
    try {
      final lengths = await context.read<VirtualChannelsProvider>().blockLengths(List.of(_blocks));
      if (mounted) setState(() => _lengths = lengths);
    } catch (e, st) {
      appLogger.w('Virtual channels: could not work out block lengths', error: e, stackTrace: st);
    }
  }

  void _close() => Navigator.of(context).pop<List<ChannelBlock>>(_changed ? _blocks : null);

  Future<void> _edit(ChannelBlock? block, {bool marathon = false}) async {
    final index = block == null ? -1 : _blocks.indexWhere((b) => b.id == block.id);
    final result = await Navigator.of(context).push<BlockEditorResult>(
      MaterialPageRoute(
        builder: (_) => BlockEditorScreen(block: index < 0 ? null : _blocks[index], marathon: marathon),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final edited = result.block;
      if (index < 0) {
        if (edited != null) _blocks.add(edited);
      } else if (edited == null) {
        _blocks.removeAt(index);
      } else {
        _blocks[index] = edited;
      }
      _changed = true;
    });
    await _countLengths();
  }

  void _fix(BlockOverlap overlap, int startMinute) {
    final index = _blocks.indexWhere((b) => b.id == overlap.later.id);
    if (index < 0) return;
    setState(() {
      _blocks[index] = blockStartingAt(_blocks[index], startMinute);
      _changed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final muted = tokens(context).textMuted;
    final overlaps = overlapsOf(_blocks, _lengths);
    final overlapping = {
      for (final o in overlaps) ...[o.first.id, o.later.id],
    };
    final weekly = [
      for (final block in _blocks)
        if (!block.recurrence.isOnce) block,
    ];
    final once = [
      for (final block in _blocks)
        if (block.recurrence.isOnce) block,
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: EditorPage(
        title: vc.weekScheduleOf(name: widget.channelName),
        onBack: _close,
        body: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(vc.weekScheduleHint, style: TextStyle(color: muted)),
            ),
            SettingRow(
              title: vc.done,
              icon: Symbols.check_rounded,
              emphasized: true,
              autofocus: overlaps.isEmpty,
              onSelect: _close,
            ),
            for (final (index, overlap) in overlaps.indexed)
              _OverlapCard(
                overlap: overlap,
                is24Hour: is24Hour,
                autofocus: index == 0,
                onFix: switch (overlap.fixStartMinute) {
                  final start? => () => _fix(overlap, start),
                  null => null,
                },
                onEdit: () => _edit(overlap.later),
              ),
            if (weekly.isNotEmpty) ...[
              const SizedBox(height: 12),
              _Legend(muted: muted),
              const SizedBox(height: 8),
              _WeekGrid(
                airings: blockAirings(weekly, (block) => _lengths[block.id]),
                overlapping: overlapping,
                is24Hour: is24Hour,
                onSelect: (block) => _edit(block),
              ),
            ],
            if (once.isNotEmpty) ...[
              SectionLabel(vc.oneTime),
              for (final block in once)
                SettingRow(
                  title: block.title,
                  value: recurrenceLabel(block.recurrence, is24Hour: is24Hour),
                  icon: overlapping.contains(block.id)
                      ? Symbols.warning_rounded
                      : (block is MarathonBlock ? Symbols.movie_rounded : Symbols.schedule_rounded),
                  onSelect: () => _edit(block),
                ),
            ],
            const SizedBox(height: 12),
            SettingRow(title: vc.addTimeSlot, icon: Symbols.add_rounded, onSelect: () => _edit(null)),
            SettingRow(title: vc.addMarathon, icon: Symbols.add_rounded, onSelect: () => _edit(null, marathon: true)),
          ],
        ),
      ),
    );
  }
}

/// One overlap: what happens, and the fix (move the later block to when the
/// first ends) or Edit.
class _OverlapCard extends StatelessWidget {
  const _OverlapCard({
    required this.overlap,
    required this.is24Hour,
    required this.onEdit,
    this.onFix,
    this.autofocus = false,
  });

  final BlockOverlap overlap;
  final bool is24Hour;
  final VoidCallback? onFix;
  final VoidCallback onEdit;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final fixAt = overlap.fixStartMinute;
    final firstEnds = startTimeLabel(overlap.firstEndMinute, is24Hour: is24Hour);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _overlapFill,
        border: Border.all(color: _overlapEdge),
        borderRadius: const BorderRadius.all(Radius.circular(12)),
      ),
      child: Column(
        crossAxisAlignment: .start,
        children: [
          Row(
            children: [
              const Icon(Symbols.warning_rounded, color: _overlapEdge),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  vc.overlapTitle(later: overlap.later.title, first: overlap.first.title),
                  style: const TextStyle(color: _onBlock, fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(36, 4, 0, 8),
            child: Text(
              '${overlapWhen(overlap, is24Hour: is24Hour)}. '
              '${vc.overlapExplain(later: overlap.later.title, first: overlap.first.title, time: firstEnds)}',
              style: const TextStyle(color: Color(0xFFE7D9BD), fontSize: 15),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: Row(
              children: [
                if (onFix != null && fixAt != null)
                  Expanded(
                    child: SettingRow(
                      title: vc.moveItTo(time: startTimeLabel(fixAt, is24Hour: is24Hour)),
                      icon: Symbols.schedule_rounded,
                      emphasized: true,
                      autofocus: autofocus,
                      onSelect: onFix!,
                    ),
                  ),
                Expanded(
                  child: SettingRow(
                    title: vc.editNamed(name: overlap.later.title),
                    icon: Symbols.edit_rounded,
                    autofocus: autofocus && (onFix == null || fixAt == null),
                    onSelect: onEdit,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.muted});

  final Color muted;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    Widget swatch(Color fill, Color edge, {bool outline = false}) => Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        color: outline ? null : fill,
        border: outline ? Border.all(color: edge, width: 2) : Border(left: BorderSide(color: edge, width: 4)),
        borderRadius: const BorderRadius.all(Radius.circular(4)),
      ),
    );
    Widget item(Widget mark, String label) => Row(
      mainAxisSize: .min,
      children: [mark, const SizedBox(width: 8), Text(label, style: TextStyle(color: muted))],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        spacing: 22,
        runSpacing: 8,
        children: [
          item(swatch(_slotFill, _slotEdge), vc.timeSlot),
          item(swatch(_marathonFill, _marathonEdge), vc.marathon),
          item(swatch(_overlapFill, _overlapEdge, outline: true), vc.overlapLabel),
        ],
      ),
    );
  }
}

/// The week as a grid: days across, hours down (from 6 AM, or earlier when
/// a block starts earlier, to midnight). Each block is one focus stop;
/// blocks that share time on a day sit side by side.
class _WeekGrid extends StatelessWidget {
  const _WeekGrid({
    required this.airings,
    required this.overlapping,
    required this.is24Hour,
    required this.onSelect,
  });

  final List<BlockAiring> airings;
  final Set<String> overlapping;
  final bool is24Hour;
  final ValueChanged<ChannelBlock> onSelect;

  static const _hourHeight = 36.0;
  static const _labelWidth = 72.0;
  static const _headerHeight = 28.0;

  @override
  Widget build(BuildContext context) {
    final muted = tokens(context).textMuted;
    final line = muted.withValues(alpha: 0.18);
    final earliest = airings.fold<int>(6 * 60, (m, a) => a.startMinute < m ? a.startMinute : m);
    final fromHour = earliest ~/ 60;
    final hours = 24 - fromHour;
    final gridHeight = hours * _hourHeight;
    double y(int minute) => (minute - fromHour * 60) / 60 * _hourHeight;

    return Container(
      padding: const EdgeInsets.fromLTRB(0, 12, 12, 16),
      decoration: BoxDecoration(
        color: muted.withValues(alpha: 0.08),
        borderRadius: const BorderRadius.all(Radius.circular(14)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final dayWidth = (constraints.maxWidth - _labelWidth) / 7;
          return SizedBox(
            height: _headerHeight + gridHeight,
            child: Stack(
              children: [
                // Day names.
                for (var day = DateTime.monday; day <= DateTime.sunday; day++)
                  Positioned(
                    left: _labelWidth + (day - 1) * dayWidth,
                    width: dayWidth,
                    top: 0,
                    height: _headerHeight,
                    child: Center(
                      child: Text(weekdayName(day), style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ),
                // Hour lines and labels, every two hours.
                for (var h = fromHour; h <= 24; h += 2) ...[
                  Positioned(
                    left: 0,
                    width: _labelWidth - 10,
                    top: _headerHeight + (h - fromHour) * _hourHeight - 8,
                    child: Text(
                      startTimeLabel(h * 60, is24Hour: is24Hour),
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                  ),
                  Positioned(
                    left: _labelWidth,
                    right: 0,
                    top: _headerHeight + (h - fromHour) * _hourHeight,
                    height: 1,
                    child: ColoredBox(color: line),
                  ),
                ],
                // Day dividers.
                for (var day = 0; day <= 7; day++)
                  Positioned(
                    left: _labelWidth + day * dayWidth,
                    width: 1,
                    top: _headerHeight,
                    height: gridHeight,
                    child: ColoredBox(color: line),
                  ),
                // Blocks.
                for (var day = DateTime.monday; day <= DateTime.sunday; day++)
                  for (final placed in _lanes([
                    for (final a in airings)
                      if (a.weekday == day) a,
                  ]))
                    Positioned(
                      left: _labelWidth + (day - 1) * dayWidth + 3 + placed.lane * (dayWidth - 6) / placed.lanes,
                      width: (dayWidth - 6) / placed.lanes - (placed.lanes > 1 ? 2 : 0),
                      top: _headerHeight + y(placed.airing.startMinute) + 1,
                      height: (y(placed.airing.endMinute.clamp(0, 24 * 60)) - y(placed.airing.startMinute) - 2).clamp(
                        24.0,
                        gridHeight,
                      ),
                      child: _BlockTile(
                        airing: placed.airing,
                        overlapping: overlapping.contains(placed.airing.block.id),
                        is24Hour: is24Hour,
                        onSelect: () => onSelect(placed.airing.block),
                      ),
                    ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// [dayAirings] placed in lanes, so ones that share time sit side by side.
  static List<({BlockAiring airing, int lane, int lanes})> _lanes(List<BlockAiring> dayAirings) {
    final sorted = [...dayAirings]..sort((a, b) => a.startMinute.compareTo(b.startMinute));
    final laneEnds = <int>[];
    final placed = <(BlockAiring, int)>[];
    for (final airing in sorted) {
      var lane = laneEnds.indexWhere((end) => end <= airing.startMinute);
      if (lane < 0) {
        laneEnds.add(airing.endMinute);
        lane = laneEnds.length - 1;
      } else {
        laneEnds[lane] = airing.endMinute;
      }
      placed.add((airing, lane));
    }
    return [for (final (airing, lane) in placed) (airing: airing, lane: lane, lanes: laneEnds.length)];
  }
}

class _BlockTile extends StatelessWidget {
  const _BlockTile({
    required this.airing,
    required this.overlapping,
    required this.is24Hour,
    required this.onSelect,
  });

  final BlockAiring airing;
  final bool overlapping;
  final bool is24Hour;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final block = airing.block;
    final when =
        '${startTimeLabel(airing.startMinute, is24Hour: is24Hour)} – '
        '${startTimeLabel(airing.endMinute, is24Hour: is24Hour)}';
    return FocusableWrapper(
      useBackgroundFocus: true,
      disableScale: true,
      autoScroll: true,
      onSelect: onSelect,
      semanticLabel: [
        block.title,
        weekdayName(airing.weekday, long: true),
        when,
        if (airing.pastMidnight) vc.pastMidnight,
        if (overlapping) vc.overlapLabel,
      ].join(', '),
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        borderRadius: const BorderRadius.all(Radius.circular(8)),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 5, 6, 5),
          decoration: BoxDecoration(
            color: _fillOf(block),
            borderRadius: const BorderRadius.all(Radius.circular(8)),
            border: overlapping
                ? Border.all(color: _overlapEdge, width: 2)
                : Border(left: BorderSide(color: _edgeOf(block), width: 4)),
          ),
          // One text, clipped to the block: a short block shows what fits.
          child: ClipRect(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: block.title,
                    style: const TextStyle(color: _onBlock, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: '\n$when', style: const TextStyle(color: _onBlockMuted, fontSize: 12)),
                  if (airing.pastMidnight)
                    TextSpan(
                      text: '\n${vc.pastMidnight}',
                      style: const TextStyle(color: _onBlockMuted, fontSize: 12),
                    ),
                ],
              ),
              style: const TextStyle(height: 1.3),
            ),
          ),
        ),
      ),
    );
  }
}
