import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/formatters.dart';
import '../../utils/snackbar_helper.dart';
import '../../widgets/optimized_media_image.dart';
import '../channel_launcher.dart';
import '../channel_schedule.dart';
import '../guide_controls.dart';
import '../program_title.dart';
import '../seasons.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart';
import 'channel_settings_screen.dart';
import 'default_focus.dart';
import 'reminder_ui.dart';
import 'ztv_style.dart';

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

/// A cable-box guide of what every channel airs over the next [guideSpan]:
/// the highlighted program's details on top, channels down the side and
/// half hours across. Selecting a program airing now tunes to it; a later
/// one says when it starts.
class ChannelGuideScreen extends StatefulWidget {
  const ChannelGuideScreen({super.key});

  @override
  State<ChannelGuideScreen> createState() => _ChannelGuideScreenState();
}

/// The program the remote is on, for the details panel.
typedef _Highlight = ({VirtualChannel channel, ScheduledProgram program, MediaItem item});

class _ChannelGuideScreenState extends State<ChannelGuideScreen> {
  static const _minuteWidth = 6.0;
  static const _rowHeight = 42.0;
  static const _labelWidth = 180.0;
  static const _headerHeight = 30.0;
  static const _gap = 3.0;

  late DateTime _from = guideStart(DateTime.now());
  final Map<String, List<(ScheduledProgram, MediaItem)>> _programs = {};
  Timer? _tick;
  _Highlight? _highlight;

  /// Rows load as they come near the screen, a few at a time, so a guide of
  /// 100+ channels opens at once and never asks every server for every
  /// channel together.
  final _vertical = ScrollController();

  /// The window each loaded row's programs are for.
  final Map<String, DateTime> _loadedFor = {};
  final List<String> _queue = [];
  final Set<String> _running = {};

  /// Bumped by [_reload]: a load begun before it is out of date when it
  /// lands (the channel may have been edited) and is loaded again.
  int _generation = 0;
  static const _loadsAtOnce = 4;

  /// Rows past the screen loaded ahead, above and below.
  static const _aheadAbove = 4;
  static const _aheadBelow = 8;
  bool _checkScheduled = false;

  @override
  void initState() {
    super.initState();
    _vertical.addListener(_loadNearView);
    // Keep the "now" marking and the window current while the guide is open.
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      final start = guideStart(DateTime.now());
      if (start != _from) {
        _from = start;
        _loadNearView();
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _vertical.dispose();
    super.dispose();
  }

  DateTime get _to => _from.add(guideSpan);

  /// What [channel] airs in the window, once loaded.
  List<(ScheduledProgram, MediaItem)> _programsOn(VirtualChannel channel) => _programs[channel.id] ?? const [];

  /// Queue the rows on screen (and a few either side) that have no
  /// programs for the current window yet; those on screen go first.
  void _loadNearView() {
    if (!mounted) return;
    final channels = context.read<VirtualChannelsProvider>().channels;
    if (channels.isEmpty) return;
    const rowPitch = _rowHeight + _gap;
    var first = 0;
    var last = 12;
    if (_vertical.hasClients) {
      final position = _vertical.position;
      first = ((position.pixels - _headerHeight) / rowPitch).floor();
      last = ((position.pixels + position.viewportDimension - _headerHeight) / rowPitch).ceil();
    }
    int at(int i) => i < 0 ? 0 : (i > channels.length ? channels.length : i);
    final onScreen = [for (var i = at(first); i < at(last + 1); i++) channels[i].id];
    final around = [
      for (var i = at(first - _aheadAbove); i < at(first); i++) channels[i].id,
      for (var i = at(last + 1); i < at(last + 1 + _aheadBelow); i++) channels[i].id,
    ];
    final wanted = [
      for (final id in [...onScreen, ...around])
        if (_loadedFor[id] != _from && !_running.contains(id)) id,
    ];
    if (wanted.isEmpty) return;
    // What the viewer moved to goes ahead of what was queued before.
    _queue
      ..removeWhere(wanted.contains)
      ..insertAll(0, wanted);
    _pump();
  }

  void _pump() {
    final provider = context.read<VirtualChannelsProvider>();
    while (_running.length < _loadsAtOnce && _queue.isNotEmpty) {
      final id = _queue.removeAt(0);
      final channel = provider.channelById(id);
      if (channel == null || _loadedFor[id] == _from) continue;
      _running.add(id);
      unawaited(_loadOne(provider, channel));
    }
  }

  Future<void> _loadOne(VirtualChannelsProvider provider, VirtualChannel channel) async {
    final from = _from;
    final generation = _generation;
    try {
      final run = await provider.schedule(channel, until: from.add(guideSpan));
      if (!mounted || generation != _generation) return;
      setState(() {
        _programs[channel.id] = run == null ? const [] : run.guide(from, from.add(guideSpan));
        _loadedFor[channel.id] = from;
        // Until the remote moves, the details show the first channel's
        // program on now.
        if (_highlight == null && _programs[channel.id]!.isNotEmpty) {
          final (program, item) = _programs[channel.id]!.first;
          _highlight = (channel: channel, program: program, item: item);
        }
      });
    } catch (e, st) {
      appLogger.w('Virtual channels: guide could not load ${channel.name}', error: e, stackTrace: st);
      if (mounted && generation == _generation) {
        setState(() {
          _programs.putIfAbsent(channel.id, () => const []);
          _loadedFor[channel.id] = from;
        });
      }
    } finally {
      _running.remove(channel.id);
      if (mounted) {
        // The window may have moved on, or the channels changed, meanwhile:
        // this row's turn again.
        if (from != _from || generation != _generation) _loadNearView();
        _pump();
      }
    }
  }

  /// After a build, load whatever new rows came near the screen (channels
  /// added, the first frame).
  void _checkAfterBuild() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      _loadNearView();
    });
  }

  Future<void> _select(VirtualChannel channel, ScheduledProgram program, MediaItem item) async {
    final now = DateTime.now();
    if (program.airsAt(now)) {
      final tuned = await tuneToChannel(context, channel);
      if (!tuned && mounted) showErrorSnackBar(context, t.virtualChannels.nothingOnNow(channel: channel.name));
      return;
    }
    if (program.start.isAfter(now)) {
      // Later: offer a reminder that switches to it when it starts.
      await offerReminder(context, channel, item: item, start: program.start);
      return;
    }
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final title = programTitle(item);
    final time = formatClockTime(program.start.toLocal(), is24Hour: is24Hour);
    final where = '${channel.number} ${channel.name}';
    showAppSnackBar(context, t.virtualChannels.programAired(title: title, time: time, channel: where));
  }

  /// Load the channels' programs again, after channels changed.
  void _reload() {
    setState(() {
      _generation++;
      _programs.clear();
      _loadedFor.clear();
      _queue.clear();
      _highlight = null;
    });
    _loadNearView();
  }

  /// Open [screen] over the guide, then reload what it may have changed.
  Future<void> _openOver(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
    if (mounted) _reload();
  }

  /// What to do with [channel]: Select on its name, or hold Select on one of
  /// its programs (a later [program] can get a reminder). Channels are added
  /// and edited from here too.
  Future<void> _options(VirtualChannel channel, {ScheduledProgram? program, MediaItem? item}) async {
    final vc = t.virtualChannels;
    final reminders = context.read<VirtualChannelsProvider>().reminders;
    await reminders.load();
    if (!mounted) return;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final where = '${channel.number} ${channel.name}';
    final later = program != null && item != null && program.start.isAfter(DateTime.now())
        ? (program: program, item: item, set: reminders.has(channel.id, program.start))
        : null;
    final choice = await showOptionPickerDialog<_GuideAction>(
      context,
      title: item == null ? where : '${programTitle(item)} · $where',
      options: [
        (icon: Symbols.play_arrow_rounded, label: vc.watchChannel(channel: where), value: .watch),
        if (later != null)
          later.set
              ? (icon: Symbols.notifications_off_rounded, label: vc.reminderCancel, value: .remind)
              : (
                  icon: Symbols.notifications_active_rounded,
                  label: vc.remindMeAt(time: ztvClock(later.program.start, is24Hour: is24Hour)),
                  value: .remind,
                ),
        if (program != null && item != null && program.end.isAfter(DateTime.now())) ...[
          (icon: Symbols.skip_next_rounded, label: vc.skipAiring, value: .skip),
          (
            icon: Symbols.visibility_off_rounded,
            label: item.kind == MediaKind.episode ? vc.hideEpisode : vc.hideMovie,
            value: .hide,
          ),
          if (showKeyOf(item) != null) (icon: Symbols.block_rounded, label: vc.hideSeries, value: .hideShow),
        ],
        if (channel.hiddenPrograms.isNotEmpty) (icon: Symbols.undo_rounded, label: vc.restoreHidden, value: .restore),
        (icon: Symbols.edit_rounded, label: vc.editChannel, value: .edit),
        (icon: Symbols.add_rounded, label: vc.newChannel, value: .add),
        (icon: Symbols.settings_rounded, label: vc.channelSettings, value: .settings),
      ],
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case _GuideAction.watch:
        final tuned = await tuneToChannel(context, channel);
        if (!tuned && mounted) showErrorSnackBar(context, vc.nothingOnNow(channel: channel.name));
      case _GuideAction.remind:
        if (later == null) return;
        await setReminder(context, channel, item: later.item, start: later.program.start, on: !later.set);
      case _GuideAction.skip:
      case _GuideAction.hide:
      case _GuideAction.hideShow:
      case _GuideAction.restore:
        final provider = context.read<VirtualChannelsProvider>();
        String? restoreKey;
        if (choice == .restore) {
          restoreKey = await showOptionPickerDialog<String>(
            context,
            title: vc.restoreHidden,
            options: [
              for (final entry in channel.hiddenPrograms.entries)
                (icon: Symbols.undo_rounded, label: entry.value, value: entry.key),
            ],
          );
          if (restoreKey == null || !mounted) return;
        } else if (choice != .skip && item != null) {
          final label = choice == .hideShow
              ? vc.hideSeries
              : item.kind == MediaKind.episode
              ? vc.hideEpisode
              : vc.hideMovie;
          final title = choice == .hideShow ? item.grandparentTitle! : programTitle(item);
          final confirmed = await showConfirmDialog(
            context,
            title: label,
            message: '$title · $where',
            confirmText: t.common.confirm,
          );
          if (!mounted || !confirmed) return;
        }
        final latest = provider.channelById(channel.id);
        if (latest == null) return;
        final updated = switch (choice) {
          _GuideAction.restore => latest.restoreProgram(restoreKey!),
          _GuideAction.skip => latest.skipAiring(program!, DateTime.now()),
          _ => latest.hideProgram(item!, wholeShow: choice == .hideShow),
        };
        if (identical(latest, updated)) return;
        try {
          await provider.save(updated);
          if (choice != .restore && later != null && later.set) await reminders.remove(channel.id, later.program.start);
          if (!mounted) return;
          _reload();
          showSuccessSnackBar(context, switch (choice) {
            _GuideAction.skip => vc.airingSkipped,
            _GuideAction.restore => vc.programRestored,
            _ => vc.programHidden,
          });
        } catch (e, st) {
          appLogger.w('Could not update channel guide', error: e, stackTrace: st);
          if (mounted) showErrorSnackBar(context, vc.guideSaveFailed);
        }
      case _GuideAction.edit:
        await _openOver(ChannelEditorScreen(channel: channel));
      case _GuideAction.add:
        await _openOver(const ChannelEditorScreen());
      case _GuideAction.settings:
        await _openOver(const ChannelSettingsScreen());
    }
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final provider = context.watch<VirtualChannelsProvider>();
    final channels = provider.channels;
    final reminders = provider.reminders;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final width = guideSpan.inMinutes * _minuteWidth;
    final now = DateTime.now();
    final first = channels.firstOrNull;
    _checkAfterBuild();

    // Always something focused, so Select and Back work from the start.
    return DefaultFocus(
      child: Scaffold(
        backgroundColor: Ztv.navy,
        body: Focus(
          canRequestFocus: false,
          onKeyEvent: (_, event) => handleBackKeyNavigation(context, event),
          child: DecoratedBox(
            decoration: Ztv.background,
            child: DefaultTextStyle.merge(
              style: Ztv.text(18, color: Ztv.white),
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: .stretch,
                  children: [
                    _Details(highlight: _highlight, now: now, is24Hour: is24Hour),
                    Expanded(
                      child: channels.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisSize: .min,
                                children: [
                                  Text(vc.noChannelsYet, style: Ztv.text(22, color: Ztv.mist)),
                                  const SizedBox(height: 16),
                                  FocusableWrapper(
                                    autofocus: true,
                                    disableScale: true,
                                    delegateFocusBorder: true,
                                    onSelect: () => unawaited(_openOver(const ChannelEditorScreen())),
                                    semanticLabel: vc.newChannel,
                                    child: GestureDetector(
                                      onTap: () => unawaited(_openOver(const ChannelEditorScreen())),
                                      child: ZtvBox(
                                        tone: ZtvTone.badge,
                                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                                        child: Row(
                                          mainAxisSize: .min,
                                          children: [
                                            const Icon(Symbols.add_rounded, size: 20),
                                            const SizedBox(width: 8),
                                            Text(vc.newChannel, style: Ztv.text(18, weight: FontWeight.w700)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : SingleChildScrollView(
                              controller: _vertical,
                              padding: const EdgeInsets.fromLTRB(40, 0, 40, 12),
                              child: Row(
                                crossAxisAlignment: .start,
                                children: [
                                  // Channel names stay put while the times scroll sideways.
                                  SizedBox(
                                    width: _labelWidth,
                                    child: Column(
                                      children: [
                                        SizedBox(
                                          height: _headerHeight,
                                          child: ZtvBox(
                                            tone: ZtvTone.header,
                                            padding: const EdgeInsets.symmetric(horizontal: 12),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: Text(ztvDay(_from), style: Ztv.text(15, weight: FontWeight.w700)),
                                            ),
                                          ),
                                        ),
                                        for (final channel in channels)
                                          Padding(
                                            padding: const EdgeInsets.only(top: _gap),
                                            child: SizedBox(
                                              height: _rowHeight,
                                              child: _ChannelLabel(
                                                semanticLabel: vc.channelSemantic(
                                                  number: channel.number,
                                                  name: channel.name,
                                                ),
                                                onSelect: () => unawaited(_options(channel)),
                                                onLongPress: () => unawaited(
                                                  _openOver(ChannelEditorScreen(channel: channel)),
                                                ),
                                                child: Row(
                                                  children: [
                                                    SizedBox(
                                                      width: 42,
                                                      child: Text(
                                                        '${channel.number}',
                                                        style: Ztv.text(19, weight: FontWeight.w800),
                                                      ),
                                                    ),
                                                    Expanded(
                                                      child: Text(
                                                        channel.name.toUpperCase(),
                                                        maxLines: 2,
                                                        overflow: .ellipsis,
                                                        style: Ztv.text(13, weight: FontWeight.w700, height: 1.05),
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
                                  const SizedBox(width: _gap),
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
                                              child: Row(
                                                children: [
                                                  for (var m = 0; m < guideSpan.inMinutes; m += 30)
                                                    Padding(
                                                      padding: EdgeInsets.only(
                                                        right: m + 30 < guideSpan.inMinutes ? _gap : 0,
                                                      ),
                                                      child: SizedBox(
                                                        width: 30 * _minuteWidth - _gap,
                                                        child: ZtvBox(
                                                          tone: ZtvTone.header,
                                                          padding: const EdgeInsets.symmetric(horizontal: 12),
                                                          child: Align(
                                                            alignment: Alignment.centerLeft,
                                                            child: Text(
                                                              ztvClock(
                                                                _from.add(Duration(minutes: m)),
                                                                is24Hour: is24Hour,
                                                              ),
                                                              style: Ztv.text(15, weight: FontWeight.w700),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            for (final channel in channels)
                                              Padding(
                                                padding: const EdgeInsets.only(top: _gap),
                                                child: SizedBox(
                                                  height: _rowHeight,
                                                  child: _programs.containsKey(channel.id)
                                                      ? Stack(
                                                          children: [
                                                            for (final (program, item) in _programsOn(channel))
                                                              if (guideCell(program, _from, _to) case final cell?)
                                                                Positioned(
                                                                  left: cell.start * _minuteWidth,
                                                                  width: cell.length * _minuteWidth,
                                                                  top: 0,
                                                                  bottom: 0,
                                                                  child: _ProgramCell(
                                                                    // Opens on what's on now, first channel.
                                                                    autofocus: channel == first && program.airsAt(now),
                                                                    width: cell.length * _minuteWidth,
                                                                    item: item,
                                                                    kind: channel.effectiveKind,
                                                                    reminder: reminders.has(channel.id, program.start),
                                                                    onLongPress: () => unawaited(
                                                                      _options(channel, program: program, item: item),
                                                                    ),
                                                                    continued: program.start.isBefore(_from),
                                                                    onAir: program.airsAt(now),
                                                                    onFocus: () => setState(
                                                                      () => _highlight = (
                                                                        channel: channel,
                                                                        program: program,
                                                                        item: item,
                                                                      ),
                                                                    ),
                                                                    onSelect: () => _select(channel, program, item),
                                                                  ),
                                                                ),
                                                          ],
                                                        )
                                                      : ZtvBox(
                                                          child: Align(
                                                            alignment: Alignment.centerLeft,
                                                            child: Text(
                                                              vc.loading,
                                                              style: Ztv.text(14, color: Ztv.sky),
                                                            ),
                                                          ),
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
                    ),
                    // The remote's keys, like a set-top box's help bar.
                    Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 40),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xFF24135E), Color(0xFF120A3A)],
                        ),
                        border: Border(top: BorderSide(color: Ztv.headerBottom, width: 2)),
                      ),
                      alignment: Alignment.centerLeft,
                      child: Text(vc.guideKeys, style: Ztv.text(14, weight: FontWeight.w500, color: Ztv.mist)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The top of the guide: the highlighted program's title, time, channel
/// and description, with its poster.
class _Details extends StatelessWidget {
  const _Details({required this.highlight, required this.now, required this.is24Hour});

  final _Highlight? highlight;
  final DateTime now;
  final bool is24Hour;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final h = highlight;
    final item = h?.item;
    final show = item?.grandparentTitle?.trim();
    final isEpisode = show != null && show.isNotEmpty;
    final title = item == null ? '' : (show != null && show.isNotEmpty ? show : item.displayTitle);
    final season = item?.parentIndex;
    final episode = item?.index;
    final detail = item == null
        ? null
        : isEpisode
        ? [
            if (item.title?.trim() case final name? when name.isNotEmpty && name != show) '"$name"',
            if (season != null && episode != null) 'S${season}E$episode',
          ].join(' · ')
        : null;
    final summary = item?.summary?.trim();
    final client = item == null ? null : context.read<VirtualChannelsProvider>().clientFor(item.serverId);
    return SizedBox(
      height: 270,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(40, 18, 40, 14),
        child: Row(
          crossAxisAlignment: .stretch,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Row(
                    children: [
                      const ZtvBadge(size: 20),
                      const SizedBox(width: 12),
                      Text(vc.guide.toUpperCase(), style: Ztv.text(17, weight: FontWeight.w700, letterSpacing: 1.5)),
                      const Spacer(),
                      Text(
                        '${ztvDay(now)}  ${ztvClock(now, is24Hour: is24Hour)}',
                        style: Ztv.text(16, weight: FontWeight.w600, color: Ztv.sky),
                      ),
                    ],
                  ),
                  if (h != null && item != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: .ellipsis,
                      style: Ztv.text(28, weight: FontWeight.w800, color: Ztv.yellow, shadows: Ztv.dropShadow),
                    ),
                    if (detail != null && detail.isNotEmpty)
                      Text(detail, maxLines: 1, overflow: .ellipsis, style: Ztv.text(17, weight: FontWeight.w500)),
                    Text(
                      [
                        [
                          ztvClock(h.program.start, is24Hour: is24Hour),
                          ztvClock(h.program.end, is24Hour: is24Hour),
                        ].join('-'),
                        '${h.channel.number} ${h.channel.name.toUpperCase()}',
                      ].join(' · '),
                      style: Ztv.text(15, weight: FontWeight.w600, color: Ztv.sky),
                    ),
                    if (summary != null && summary.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Expanded(
                        child: Text(
                          summary,
                          maxLines: 5,
                          overflow: .ellipsis,
                          style: Ztv.text(15, weight: FontWeight.w400, color: Ztv.mist, height: 1.3),
                        ),
                      ),
                    ],
                    if (item.contentRating case final rating? when rating.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: ZtvBox(
                          tone: ZtvTone.badge,
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                          child: Text(rating, style: Ztv.text(13, weight: FontWeight.w700)),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            if (item != null) ...[
              const SizedBox(width: 32),
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: Ztv.badgeLine, width: 4),
                  boxShadow: const [BoxShadow(color: Ztv.badgeBottom, spreadRadius: 4)],
                ),
                child: OptimizedMediaImage.poster(
                  client: client,
                  imagePath: item.posterThumb(),
                  width: 152,
                  height: 228,
                  fallbackIcon: Symbols.live_tv_rounded,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProgramCell extends StatelessWidget {
  const _ProgramCell({
    this.autofocus = false,
    required this.width,
    required this.item,
    required this.kind,
    required this.reminder,
    required this.onLongPress,
    required this.continued,
    required this.onAir,
    required this.onFocus,
    required this.onSelect,
  });

  final bool autofocus;

  /// The cell's width in the grid; very short programs get no text.
  final double width;
  final MediaItem item;

  /// The channel's kind, which decides how [item] is named.
  final ChannelKind kind;

  /// A reminder is set for it.
  final bool reminder;

  /// Hold Select: the channel's options.
  final VoidCallback onLongPress;

  /// It began before the guide's first half hour.
  final bool continued;
  final bool onAir;
  final VoidCallback onFocus;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final title = guideTitle(item, kind);
    return Padding(
      padding: const EdgeInsets.only(right: 3),
      child: FocusableWrapper(
        autofocus: autofocus,
        autoScroll: true,
        disableScale: true,
        delegateFocusBorder: true,
        enableLongPress: true,
        onSelect: onSelect,
        onLongPress: onLongPress,
        onFocusChange: (focused) {
          if (focused) onFocus();
        },
        semanticLabel: onAir ? '$title, ${t.virtualChannels.onNow}' : title,
        child: GestureDetector(
          onTap: onSelect,
          onLongPress: onLongPress,
          child: ZtvBox(
            tone: toneFor(item),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: width < 40
                ? const SizedBox.expand()
                : Row(
                    children: [
                      if (reminder) ...[
                        const Icon(Symbols.notifications_active_rounded, size: 15),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          continued ? '◀ $title' : title,
                          maxLines: 1,
                          overflow: .ellipsis,
                          style: Ztv.text(15, weight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

enum _GuideAction { watch, remind, skip, hide, hideShow, restore, edit, add, settings }

/// A channel's number and name at the left of the guide. Select opens its
/// options; holding Select edits it.
class _ChannelLabel extends StatelessWidget {
  const _ChannelLabel({
    required this.semanticLabel,
    required this.onSelect,
    required this.onLongPress,
    required this.child,
  });

  final String semanticLabel;
  final VoidCallback onSelect;
  final VoidCallback onLongPress;
  final Widget child;

  @override
  Widget build(BuildContext context) => FocusableWrapper(
    autoScroll: true,
    disableScale: true,
    delegateFocusBorder: true,
    enableLongPress: true,
    onSelect: onSelect,
    onLongPress: onLongPress,
    semanticLabel: semanticLabel,
    child: GestureDetector(
      onTap: onSelect,
      onLongPress: onLongPress,
      child: ZtvBox(tone: ZtvTone.channel, padding: const EdgeInsets.symmetric(horizontal: 12), child: child),
    ),
  );
}
