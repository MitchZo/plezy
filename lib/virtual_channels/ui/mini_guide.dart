/// The guide over the picture: the channels around the one being watched,
/// each with what's on now (with time left) and what's next, so a viewer can
/// see what's on elsewhere without leaving. Up and Down move through the
/// channels, Left and Right through later programs, Select tunes, Back
/// closes; it closes by itself after a few idle seconds. Holding Select
/// opens a program's details, where it can also be hidden from its channel.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../focus/dpad_navigator.dart';
import '../../focus/dpad_select_long_press_controller.dart';
import '../../focus/key_event_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../media/media_server_client.dart';
import '../../utils/formatters.dart';
import '../../widgets/optimized_media_image.dart';
import '../program_title.dart';
import '../seasons.dart';
import '../virtual_channel.dart';
import '../virtual_channel_service.dart';
import '../virtual_channels_provider.dart';
import 'ztv_style.dart';

/// Rows shown at once: the focused channel and two either side.
const _visibleRows = 5;

/// What the guide shows for a program: its item and air times.
typedef GuideProgram = ({MediaItem item, DateTime start, DateTime end});

class MiniGuide extends StatefulWidget {
  const MiniGuide({
    super.key,
    required this.provider,
    required this.currentChannelId,
    required this.onTune,
    required this.onLater,
    required this.onClose,
    this.onHide,
    this.onBack,
    this.now = DateTime.now,
  });

  final VirtualChannelsProvider provider;
  final String currentChannelId;

  /// Tune to this channel (what it airs now).
  final ValueChanged<VirtualChannel> onTune;

  /// A later program was selected: say when it starts.
  final void Function(VirtualChannel channel, GuideProgram program) onLater;

  /// Close the guide (focus has already gone back to the player).
  final VoidCallback onClose;
  /// Never play a program on its channel again (with [wholeShow], its whole
  /// show), from its details. Null: the details offer no such thing.
  final void Function(VirtualChannel channel, GuideProgram program, {required bool wholeShow})? onHide;


  /// Back pressed in the guide; [onClose] when not given.
  final VoidCallback? onBack;

  final DateTime Function() now;

  @override
  State<MiniGuide> createState() => _MiniGuideState();
}

class _MiniGuideState extends State<MiniGuide> {
  final _scope = FocusScopeNode(debugLabel: 'mini-guide');
  final _inner = FocusNode(debugLabel: 'mini-guide-rows');
  final Map<String, ChannelRun?> _runs = {};
  late List<VirtualChannel> _channels;
  late int _focus;

  /// How many programs after the one on now the focused row shows.
  int _later = 0;
  Timer? _idle;
  Timer? _tick;

  /// Holding Select opens the highlighted program's details.
  final _selectPress = DpadSelectLongPressController();

  /// The details' highlighted action (Left and Right move it): Close first.
  int _detailsAction = 0;

  /// What the details offer for [details], Close first.
  List<_DetailsAction> _actionsFor(({VirtualChannel channel, GuideProgram program}) details) => [
    _DetailsAction.close,
    if (widget.onHide != null) ...[
      _DetailsAction.hide,
      if (showKeyOf(details.program.item) != null) _DetailsAction.hideShow,
    ],
  ];

  /// The program whose details are open, over the guide.
  ({VirtualChannel channel, GuideProgram program})? _details;
  final _detailsScroll = ScrollController();

  static const _idleFor = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    _channels = widget.provider.channels;
    final current = _channels.indexWhere((c) => c.id == widget.currentChannelId);
    _focus = current < 0 ? 0 : current;
    _resetIdle();
    // Progress bars and "until" move on while the guide is up.
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inner.requestFocus();
    });
    _loadAround(_focus);
  }

  @override
  void dispose() {
    _idle?.cancel();
    _tick?.cancel();
    _selectPress.dispose();
    _detailsScroll.dispose();
    _inner.dispose();
    _scope.dispose();
    super.dispose();
  }

  /// How far from the highlighted row schedules are worked out: the rows on
  /// screen and a couple beyond, so scrolling finds them ready.
  static const _loadRadius = 4;

  final Set<String> _requested = {};
  final List<VirtualChannel> _queue = [];
  bool _loading = false;

  /// Queue the schedules of the channels within [_loadRadius] rows of
  /// [center], nearest first. Channels far away are only worked out when
  /// the highlight gets near them.
  void _loadAround(int center) {
    final n = _channels.length;
    if (n == 0) return;
    for (var d = 0; d <= _loadRadius && d <= n ~/ 2; d++) {
      for (final index in {(center + d) % n, (center - d) % n}) {
        final channel = _channels[index];
        if (_requested.add(channel.id)) _queue.add(channel);
      }
    }
    unawaited(_pump());
  }

  /// Work out the queued schedules one at a time (those worked out ahead
  /// come back at once).
  Future<void> _pump() async {
    if (_loading) return;
    _loading = true;
    try {
      while (_queue.isNotEmpty && mounted) {
        final channel = _queue.removeAt(0);
        ChannelRun? run;
        try {
          run = await widget.provider.scheduleNow(channel);
        } catch (_) {
          run = null;
        }
        if (mounted) setState(() => _runs[channel.id] = run);
      }
    } finally {
      _loading = false;
    }
  }

  void _resetIdle() {
    _idle?.cancel();
    _idle = Timer(_idleFor, _close);
  }

  /// Give focus back to what had it before (the player).
  void _release() => _scope.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);

  void _close() {
    _idle?.cancel();
    _release();
    widget.onClose();
  }

  void _back() {
    _idle?.cancel();
    _release();
    (widget.onBack ?? widget.onClose)();
  }

  /// The programs of [channel] from the one on now (or next, when off air).
  List<GuideProgram> _programsOf(VirtualChannel channel) {
    final run = _runs[channel.id];
    if (run == null) return const [];
    final now = widget.now();
    return [for (final (program, item) in run.guide(now)) (item: item, start: program.start, end: program.end)];
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_details != null) return _onDetailsKey(event);
    if (handleBackKeyAction(event, _back) == KeyEventResult.handled) return KeyEventResult.handled;
    final n = _channels.length;
    if (n == 0) return KeyEventResult.ignored;
    // Select: a press tunes, holding it opens the program's details.
    if (event.logicalKey.isSelectKey) {
      _resetIdle();
      final result = _selectPress.handleKeyEvent(
        event,
        isOwnerActive: () => mounted && _details == null,
        onShortPress: _selectFocused,
        onLongPress: _openDetails,
      );
      return result == KeyEventResult.ignored ? KeyEventResult.handled : result;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    _resetIdle();
    if (key.isUpKey || key.isDownKey) {
      setState(() {
        _focus = (_focus + (key.isUpKey ? -1 : 1)) % n;
        _later = 0;
      });
      _loadAround(_focus);
      return KeyEventResult.handled;
    }
    if (key.isRightKey || key.isLeftKey) {
      final count = _programsOf(_channels[_focus]).length;
      setState(() => _later = (_later + (key.isRightKey ? 1 : -1)).clamp(0, count == 0 ? 0 : count - 1));
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  /// The program the highlighted row shows.
  GuideProgram? get _shown {
    final programs = _programsOf(_channels[_focus]);
    return _later < programs.length ? programs[_later] : null;
  }

  void _selectFocused() {
    if (!mounted || _channels.isEmpty) return;
    final channel = _channels[_focus];
    final shown = _shown;
    if (shown != null && shown.start.isAfter(widget.now())) {
      widget.onLater(channel, shown);
      return;
    }
    _idle?.cancel();
    _release();
    if (channel.id == widget.currentChannelId) {
      widget.onClose();
    } else {
      widget.onTune(channel);
    }
  }

  void _openDetails() {
    if (!mounted || _channels.isEmpty) return;
    final shown = _shown;
    if (shown == null) return;
    // Reading takes a while: the guide stays up until the details close.
    _idle?.cancel();
    setState(() {
      _details = (channel: _channels[_focus], program: shown);
      _detailsAction = 0;
    });
  }

  /// With the details open: Up and Down scroll them; Left and Right choose
  /// an action (Close first) and Select does it; Back closes them, back to
  /// the guide.
  KeyEventResult _onDetailsKey(KeyEvent event) {
    void close() {
      _selectPress.reset();
      setState(() => _details = null);
      _resetIdle();
    }

    if (handleBackKeyAction(event, close) == KeyEventResult.handled) return KeyEventResult.handled;
    final key = event.logicalKey;
    // The release of the long press that opened them is not a close.
    if (event is KeyUpEvent) return KeyEventResult.handled;
    final details = _details!;
    final actions = _actionsFor(details);
    if (key.isSelectKey && event is KeyDownEvent) {
      final action = actions[_detailsAction < actions.length ? _detailsAction : 0];
      if (action == _DetailsAction.close) {
        close();
      } else {
        _selectPress.reset();
        _idle?.cancel();
        _release();
        widget.onHide?.call(details.channel, details.program, wholeShow: action == _DetailsAction.hideShow);
      }
    } else if ((key.isLeftKey || key.isRightKey) && event is KeyDownEvent) {
      final next = _detailsAction + (key.isRightKey ? 1 : -1);
      if (next >= 0 && next < actions.length) setState(() => _detailsAction = next);
    } else if ((key.isUpKey || key.isDownKey) && _detailsScroll.hasClients) {
      final position = _detailsScroll.position;
      final target = (position.pixels + (key.isDownKey ? 80 : -80)).clamp(0.0, position.maxScrollExtent).toDouble();
      unawaited(_detailsScroll.animateTo(target, duration: const Duration(milliseconds: 150), curve: Curves.easeOut));
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = widget.now();
    final n = _channels.length;
    final rows = n <= _visibleRows
        ? [for (var i = 0; i < n; i++) i]
        : [for (var d = -(_visibleRows ~/ 2); d <= _visibleRows ~/ 2; d++) (_focus + d) % n];
    final focused = n == 0 ? null : _channels[_focus];
    return Positioned(
      left: 40,
      right: 40,
      bottom: 32,
      child: FocusScope(
        node: _scope,
        onKeyEvent: _onKey,
        child: Focus(
          focusNode: _inner,
          child: Semantics(
          liveRegion: true,
          label: focused == null ? null : _rowSemantics(focused, now, is24Hour),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xF50B1650), Color(0xF5160E4A)],
              ),
              border: Border.all(color: Ztv.badgeLine, width: 3),
              boxShadow: const [BoxShadow(color: Ztv.channelBottom, spreadRadius: 3)],
            ),
            child: DefaultTextStyle.merge(
              style: Ztv.text(18, color: Ztv.white),
              child: Column(
                mainAxisSize: .min,
                crossAxisAlignment: .stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        const ZtvBadge(size: 17),
                        const SizedBox(width: 10),
                        Text(vc.guide.toUpperCase(), style: Ztv.text(15, weight: FontWeight.w700, letterSpacing: 1)),
                        const Spacer(),
                        Text(
                          '${ztvDay(now)}  ${ztvClock(now, is24Hour: is24Hour)}',
                          style: Ztv.text(15, weight: FontWeight.w600, color: Ztv.sky),
                        ),
                      ],
                    ),
                  ),
                  if (_details case final details?) ...[
                    _ProgramDetails(
                      channel: details.channel,
                      program: details.program,
                      now: now,
                      is24Hour: is24Hour,
                      scroll: _detailsScroll,
                      client: widget.provider.clientFor(details.program.item.serverId),
                    ),
                    _DetailsActions(
                      actions: _actionsFor(details),
                      selected: _detailsAction,
                      item: details.program.item,
                    ),
                  ]
                  else
                    for (final index in rows)
                      _GuideRow(
                        channel: _channels[index],
                        programs: _programsOf(_channels[index]),
                        loading: !_runs.containsKey(_channels[index].id),
                        watching: _channels[index].id == widget.currentChannelId,
                        focused: index == _focus,
                        later: index == _focus ? _later : 0,
                        now: now,
                        is24Hour: is24Hour,
                      ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _details == null ? vc.miniGuideHint : vc.detailsHint,
                      style: Ztv.text(13, weight: FontWeight.w500, color: Ztv.mist),
                    ),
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

  String _rowSemantics(VirtualChannel channel, DateTime now, bool is24Hour) {
    final vc = t.virtualChannels;
    final programs = _programsOf(channel);
    final shown = _later < programs.length ? programs[_later] : null;
    return [
      vc.channelSemantic(number: channel.number, name: channel.name),
      if (shown != null) guideTitle(shown.item, channel.effectiveKind),
      if (shown != null && !shown.start.isAfter(now))
        vc.untilTime(time: formatClockTime(shown.end.toLocal(), is24Hour: is24Hour))
      else if (shown != null)
        formatClockTime(shown.start.toLocal(), is24Hour: is24Hour),
    ].join(', ');
  }
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({
    required this.channel,
    required this.programs,
    required this.loading,
    required this.watching,
    required this.focused,
    required this.later,
    required this.now,
    required this.is24Hour,
  });

  final VirtualChannel channel;
  final List<GuideProgram> programs;
  final bool loading;
  final bool watching;
  final bool focused;
  final int later;
  final DateTime now;
  final bool is24Hour;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final shown = later < programs.length ? programs[later] : null;
    final after = later + 1 < programs.length ? programs[later + 1] : null;
    final onNow = shown != null && !shown.start.isAfter(now);
    final kind = channel.effectiveKind;
    String clock(DateTime time) => ztvClock(time, is24Hour: is24Hour);
    final progress = shown != null && onNow
        ? (now.difference(shown.start).inSeconds / shown.end.difference(shown.start).inSeconds).clamp(0.0, 1.0)
        : null;
    final about = focused && shown != null ? matchSnippet(shown.item, around: 60) : null;
    final muted = focused ? Ztv.badgeBottom : Ztv.sky;
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: .stretch,
          children: [
            SizedBox(
              width: 190,
              child: ZtvBox(
                tone: ZtvTone.channel,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Row(
                  children: [
                    SizedBox(
                      width: 44,
                      child: Text('${channel.number}', style: Ztv.text(20, weight: FontWeight.w800)),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: .center,
                        crossAxisAlignment: .start,
                        children: [
                          Text(
                            channel.name.toUpperCase(),
                            maxLines: 1,
                            overflow: .ellipsis,
                            style: Ztv.text(14, weight: FontWeight.w700),
                          ),
                          if (watching)
                            Text(
                              vc.watching.toUpperCase(),
                              style: Ztv.text(11, weight: FontWeight.w700, color: Ztv.yellow, letterSpacing: 1),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 3),
            Expanded(
              child: ZtvBox(
                tone: shown == null ? ZtvTone.cell : toneFor(shown.item),
                highlighted: focused,
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: focused ? 7 : 5),
                child: Column(
                  mainAxisAlignment: .center,
                  crossAxisAlignment: .stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            loading ? '…' : (shown == null ? vc.offAir : guideTitle(shown.item, kind)),
                            maxLines: 1,
                            overflow: .ellipsis,
                            style: Ztv.text(16, weight: FontWeight.w600),
                          ),
                        ),
                        if (shown != null) ...[
                          const SizedBox(width: 10),
                          Text(
                            onNow ? vc.untilTime(time: clock(shown.end)) : '${clock(shown.start)}-${clock(shown.end)}',
                            style: Ztv.text(14, weight: FontWeight.w500, color: muted),
                          ),
                        ],
                      ],
                    ),
                    if (progress != null) ...[
                      const SizedBox(height: 4),
                      Container(
                        height: 8,
                        decoration: BoxDecoration(
                          color: focused ? const Color(0xFFFFF6C2) : Ztv.navy,
                          border: Border.all(color: focused ? Ztv.navy : Ztv.channelLine, width: 2),
                        ),
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: progress.toDouble(),
                          heightFactor: 1,
                          child: ColoredBox(color: focused ? Ztv.channelBottom : Ztv.yellow),
                        ),
                      ),
                    ],
                    if (about != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        about,
                        maxLines: 2,
                        overflow: .ellipsis,
                        style: Ztv.text(14, weight: FontWeight.w500, color: Ztv.ink, height: 1.25),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 3),
            SizedBox(
              width: 250,
              child: ZtvBox(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    after == null ? '' : '${clock(after.start)}  ${guideTitle(after.item, kind)}',
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: Ztv.text(14, weight: FontWeight.w500, color: Ztv.mist),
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

/// A program's full details, opened by holding Select on its row: show,
/// episode, season and number, run time, year, rating, genres, when and
enum _DetailsAction { close, hide, hideShow }

/// The details' actions in a row, the highlighted one in yellow.
class _DetailsActions extends StatelessWidget {
  const _DetailsActions({required this.actions, required this.selected, required this.item});

  final List<_DetailsAction> actions;
  final int selected;
  final MediaItem item;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    String label(_DetailsAction action) => switch (action) {
      _DetailsAction.close => vc.detailsClose,
      _DetailsAction.hide => item.kind == MediaKind.episode ? vc.hideEpisode : vc.hideMovie,
      _DetailsAction.hideShow => vc.hideSeries,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          for (final (index, action) in actions.indexed) ...[
            if (index > 0) const SizedBox(width: 6),
            Flexible(
              child: ZtvBox(
                tone: index == selected ? ZtvTone.badge : ZtvTone.cell,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Text(
                  label(action),
                  maxLines: 1,
                  overflow: .ellipsis,
                  style: Ztv.text(
                    15,
                    weight: FontWeight.w700,
                    color: index == selected ? Ztv.ink : Ztv.white,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// where it airs, and the whole description (Up and Down scroll it).
class _ProgramDetails extends StatelessWidget {
  const _ProgramDetails({
    required this.channel,
    required this.program,
    required this.now,
    required this.is24Hour,
    required this.scroll,
    this.client,
  });

  final VirtualChannel channel;
  final GuideProgram program;
  final DateTime now;
  final bool is24Hour;
  final ScrollController scroll;
  final MediaServerClient? client;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final item = program.item;
    final show = item.grandparentTitle?.trim();
    final isEpisode = show != null && show.isNotEmpty;
    final title = show != null && show.isNotEmpty ? show : item.displayTitle;
    final episodeName = isEpisode ? item.title?.trim() : null;
    final season = item.parentIndex;
    final episode = item.index;
    final minutes = ((item.durationMs ?? program.end.difference(program.start).inMilliseconds) / 60000).round();
    final facts = [
      if (isEpisode && season != null && episode != null)
        vc.detailsSeasonEpisode(season: season, episode: episode)
      else if (isEpisode && season != null)
        vc.season(n: season),
      if (item.year != null) '${item.year}',
      if (minutes > 0) vc.detailsMinutes(n: minutes),
      if (item.contentRating?.trim() case final rating? when rating.isNotEmpty) rating,
      if (item.genres case final genres? when genres.isNotEmpty) genres.take(3).join(', '),
    ].join(' · ');
    final airs = [
      '${ztvClock(program.start, is24Hour: is24Hour)}-${ztvClock(program.end, is24Hour: is24Hour)}',
      '${channel.number} ${channel.name.toUpperCase()}',
    ].join(' · ');
    final summary = item.summary?.trim();
    return ZtvBox(
      padding: const EdgeInsets.all(14),
      child: SizedBox(
        height: 220,
        child: Row(
          crossAxisAlignment: .start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: Ztv.badgeLine, width: 3)),
              child: OptimizedMediaImage.poster(
                client: client,
                imagePath: item.posterThumb(),
                width: 128,
                height: 192,
                fallbackIcon: Symbols.live_tv_rounded,
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: Ztv.text(24, weight: FontWeight.w800, color: Ztv.yellow, shadows: Ztv.dropShadow),
                  ),
                  if (episodeName != null && episodeName.isNotEmpty && episodeName != show)
                    Text(
                      '"$episodeName"',
                      maxLines: 1,
                      overflow: .ellipsis,
                      style: Ztv.text(18, weight: FontWeight.w600, color: Ztv.white),
                    ),
                  if (facts.isNotEmpty)
                    Text(facts, maxLines: 1, overflow: .ellipsis, style: Ztv.text(15, color: Ztv.sky)),
                  Text(airs, maxLines: 1, overflow: .ellipsis, style: Ztv.text(15, color: Ztv.sky)),
                  const SizedBox(height: 8),
                  Expanded(
                    child: SingleChildScrollView(
                      controller: scroll,
                      child: Text(
                        summary == null || summary.isEmpty ? vc.noDescription : summary,
                        style: Ztv.text(15, weight: FontWeight.w400, color: Ztv.mist, height: 1.35),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
