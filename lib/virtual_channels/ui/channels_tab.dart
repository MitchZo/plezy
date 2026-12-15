import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../screens/livetv/live_tv_refresh_mixin.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_launcher.dart';
import '../channel_schedule.dart';
import '../hub/rooms.dart';
import '../program_title.dart';
import '../virtual_channel.dart';
import '../virtual_channel_service.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart';
import 'channel_guide_screen.dart';
import 'channel_settings_screen.dart';
import 'ztv_style.dart';

/// What a channel airs now and next, for its row.
class _NowNext {
  const _NowNext({this.now, this.nowItem, this.next, this.nextItem});

  factory _NowNext.from(ChannelRun run, DateTime time) {
    final now = run.run.programAt(time);
    ScheduledProgram? next;
    for (final program in run.run.programs) {
      if (program.start.isAfter(time) && (now == null || !program.start.isBefore(now.end))) {
        next = program;
        break;
      }
    }
    return _NowNext(
      now: now,
      nowItem: now == null ? null : run.itemFor(now),
      next: next,
      nextItem: next == null ? null : run.itemFor(next),
    );
  }

  final ScheduledProgram? now;
  final MediaItem? nowItem;
  final ScheduledProgram? next;
  final MediaItem? nextItem;
}

/// The Live TV "Channels" tab: the active profile's virtual channels with
/// what each airs now and next. Select tunes in; the Edit button (or a long
/// press) opens the editor.
class ChannelsTab extends StatefulWidget {
  const ChannelsTab({super.key, this.onNavigateUp, this.onBack});

  final VoidCallback? onNavigateUp;
  final VoidCallback? onBack;

  @override
  State<ChannelsTab> createState() => ChannelsTabState();
}

class ChannelsTabState extends State<ChannelsTab> with WidgetsBindingObserver, LiveTvRefreshMixin<ChannelsTab> {
  final _newChannelFocusNode = FocusNode(debugLabel: 'channels_tab_new');
  final Map<String, _NowNext> _nowNext = {};
  VirtualChannelsProvider? _provider;
  int _generation = 0;

  @override
  Duration get refreshInterval => const Duration(minutes: 1);

  @override
  void onRefreshTick() => unawaited(_loadSchedules());

  @override
  void onRefreshResumed(LiveTvRefreshResumeReason reason) => unawaited(_loadSchedules());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<VirtualChannelsProvider>();
    if (identical(provider, _provider)) return;
    _provider?.removeListener(_onChannelsChanged);
    _provider = provider..addListener(_onChannelsChanged);
    unawaited(_loadSchedules());
    unawaited(provider.findHub());
  }

  @override
  void dispose() {
    _provider?.removeListener(_onChannelsChanged);
    _newChannelFocusNode.dispose();
    super.dispose();
  }

  void _onChannelsChanged() => unawaited(_loadSchedules());

  /// Focus the first row (the "New channel" button).
  void focusContent() => _newChannelFocusNode.requestFocus();

  /// Re-resolve every lineup, e.g. after the libraries changed.
  Future<void> reload() async {
    _provider?.clearCache();
    await _loadSchedules();
  }

  Future<void> _loadSchedules() async {
    final provider = _provider;
    if (provider == null) return;
    final generation = ++_generation;
    for (final channel in provider.channels) {
      try {
        final run = await provider.scheduleNow(channel);
        if (!mounted || generation != _generation) return;
        if (run == null) continue;
        setState(() => _nowNext[channel.id] = _NowNext.from(run, DateTime.now()));
      } catch (e, st) {
        appLogger.w('Virtual channels: could not load ${channel.name}', error: e, stackTrace: st);
      }
    }
  }

  Future<void> _tune(VirtualChannel channel) async {
    final tuned = await tuneToChannel(context, channel);
    if (!tuned && mounted) showErrorSnackBar(context, t.virtualChannels.nothingOnNow(channel: channel.name));
  }

  Future<void> _openGuide() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelGuideScreen()));
    if (mounted) unawaited(_loadSchedules());
  }

  /// Watch what another TV has on: here as well, or moved here (the other
  /// TV closes its player).
  Future<void> _takeOver(RoomStatus room) async {
    final vc = t.virtualChannels;
    final provider = context.read<VirtualChannelsProvider>();
    final channel = provider.channels.where((c) => c.id == room.channelId).firstOrNull;
    if (channel == null) {
      showErrorSnackBar(context, vc.roomChannelMissing);
      return;
    }
    final move = await showOptionPickerDialog<bool>(
      context,
      title: '${room.name} · ${room.channelNumber}  ${room.channelName}',
      options: [
        (icon: Symbols.play_arrow_rounded, label: vc.watchHere, value: false),
        (icon: Symbols.move_down_rounded, label: vc.moveHere(room: room.name), value: true),
      ],
    );
    if (move == null || !mounted) return;
    if (move) await provider.rooms.askToStop(room);
    if (mounted) await _tune(channel);
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelSettingsScreen()));
  }

  Future<void> _openEditor([VirtualChannel? channel]) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChannelEditorScreen(channel: channel)));
    if (mounted) unawaited(_loadSchedules());
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VirtualChannelsProvider>();
    final channels = provider.channels;
    final rooms = provider.rooms.others();
    final vc = t.virtualChannels;
    final actions = <Widget>[
      _ActionRow(
        focusNode: _newChannelFocusNode,
        icon: Symbols.add_rounded,
        label: vc.newChannel,
        tone: ZtvTone.badge,
        onSelect: () => _openEditor(),
        onNavigateUp: widget.onNavigateUp,
        onBack: widget.onBack,
      ),
      if (channels.isNotEmpty)
        _ActionRow(
          icon: Symbols.calendar_view_week_rounded,
          label: vc.guide,
          onSelect: _openGuide,
          onBack: widget.onBack,
        ),
      _ActionRow(
        icon: Symbols.settings_rounded,
        label: vc.channelSettings,
        onSelect: () => unawaited(_openSettings()),
        onBack: widget.onBack,
      ),
      // What the other TVs in the house have on (with a channel hub).
      if (rooms.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
          child: Text(
            vc.inOtherRooms.toUpperCase(),
            style: Ztv.text(17, weight: FontWeight.w700, color: Ztv.headerLine, letterSpacing: 1),
          ),
        ),
        for (final room in rooms)
          _ActionRow(
            label: room.name,
            value: '${room.channelNumber}',
            subtitle: '${room.channelName} · ${room.title}',
            tone: ZtvTone.movie,
            onSelect: () => unawaited(_takeOver(room)),
            onBack: widget.onBack,
          ),
      ],
    ];

    List<Widget> listing({required bool showNext}) => [
      if (channels.isEmpty)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(vc.intro, style: Ztv.text(20, weight: FontWeight.w500, color: Ztv.mist)),
        )
      else ...[
        _ListingHeader(showNext: showNext),
        for (final channel in channels)
          _ChannelRow(
            channel: channel,
            nowNext: _nowNext[channel.id],
            showNext: showNext,
            onTune: () => _tune(channel),
            onEdit: () => _openEditor(channel),
            onBack: widget.onBack,
          ),
      ],
    ];

    return DecoratedBox(
      decoration: Ztv.background,
      child: DefaultTextStyle.merge(
        style: Ztv.text(18, color: Ztv.white),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // A TV gets the cable-box layout: actions on the left, the
            // listings beside them. Narrow screens stack them.
            if (constraints.maxWidth < 900) {
              return ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [...actions, const SizedBox(height: 16), ...listing(showNext: false)],
              );
            }
            return Row(
              crossAxisAlignment: .start,
              children: [
                SizedBox(
                  width: 320,
                  child: ListView(padding: const EdgeInsets.fromLTRB(32, 20, 0, 24), children: actions),
                ),
                const SizedBox(width: 28),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(0, 20, 32, 24),
                    children: listing(showNext: constraints.maxWidth >= 1200),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A row of the action column: a new channel, the guide, settings, or what
/// another room has on.
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.label,
    required this.onSelect,
    this.icon,
    this.value,
    this.subtitle,
    this.tone = ZtvTone.bare,
    this.focusNode,
    this.onNavigateUp,
    this.onBack,
  });

  final IconData? icon;
  final String label;
  final String? value;
  final String? subtitle;
  final ZtvTone tone;
  final FocusNode? focusNode;
  final VoidCallback onSelect;
  final VoidCallback? onNavigateUp;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: FocusableWrapper(
        focusNode: focusNode,
        autoScroll: true,
        disableScale: true,
        delegateFocusBorder: true,
        onSelect: onSelect,
        onNavigateUp: onNavigateUp,
        onBack: onBack,
        semanticLabel: [label, ?value, ?subtitle].join(', '),
        child: GestureDetector(
          onTap: onSelect,
          child: ZtvBox(
            tone: tone,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            child: Row(
              children: [
                if (icon case final icon?) ...[Icon(icon, size: 24), const SizedBox(width: 14)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(label, maxLines: 1, overflow: .ellipsis, style: Ztv.text(21, weight: FontWeight.w600)),
                      if (subtitle case final text?) _Muted(text, size: 16),
                    ],
                  ),
                ),
                if (value case final text?) ...[
                  const SizedBox(width: 12),
                  Text(text, style: Ztv.text(21, weight: FontWeight.w700)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Secondary text that stays readable when its box is highlighted.
class _Muted extends StatelessWidget {
  const _Muted(this.text, {this.size = 17});

  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    overflow: .ellipsis,
    style: Ztv.text(size, weight: FontWeight.w500, color: ZtvFocus.muted(context)),
  );
}

const _channelWidth = 230.0;
const _nextWidth = 300.0;
const _rowHeight = 76.0;
const _gap = 3.0;

/// The purple heading over the listings: Channel, On now, Next.
class _ListingHeader extends StatelessWidget {
  const _ListingHeader({required this.showNext});

  final bool showNext;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    Widget heading(String text) => ZtvBox(
      tone: ZtvTone.header,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      child: Text(text.toUpperCase(), maxLines: 1, style: Ztv.text(18, weight: FontWeight.w700)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: Row(
        children: [
          SizedBox(width: _channelWidth, child: heading(vc.listingChannel)),
          const SizedBox(width: _gap),
          Expanded(child: heading(vc.listingOnNow)),
          if (showNext) ...[const SizedBox(width: _gap), SizedBox(width: _nextWidth, child: heading(vc.listingNext))],
          const SizedBox(width: _gap + _editWidth),
        ],
      ),
    );
  }
}

const _editWidth = 64.0;

class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    required this.channel,
    required this.nowNext,
    required this.showNext,
    required this.onTune,
    required this.onEdit,
    this.onBack,
  });

  final VirtualChannel channel;
  final _NowNext? nowNext;
  final bool showNext;
  final VoidCallback onTune;
  final VoidCallback onEdit;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = nowNext?.now;
    final nowItem = nowNext?.nowItem;
    final next = nowNext?.next;
    final nextItem = nowNext?.nextItem;

    final String nowTitle;
    String? left;
    if (nowNext == null) {
      nowTitle = vc.loading;
    } else if (now != null && nowItem != null) {
      nowTitle = programTitle(nowItem);
      final remaining = now.end.difference(DateTime.now()).inMinutes;
      left = vc.minutesShort(n: remaining < 1 ? 1 : remaining);
    } else {
      nowTitle = vc.offAir;
    }
    final nextLine = next != null && nextItem != null
        ? '${ztvClock(next.start, is24Hour: is24Hour)}  ${programTitle(nextItem)}'
        : null;
    final total = now?.entry.duration.inSeconds ?? 0;
    final watched = now == null ? 0 : DateTime.now().difference(now.start).inSeconds + now.entryOffset.inSeconds;
    final double? progress = now == null || total <= 0 ? null : (watched / total).clamp(0.0, 1.0).toDouble();

    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          crossAxisAlignment: .stretch,
          children: [
            SizedBox(
              width: _channelWidth,
              child: ZtvBox(
                tone: ZtvTone.channel,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    SizedBox(
                      width: 60,
                      child: Text('${channel.number}', style: Ztv.text(30, weight: FontWeight.w800)),
                    ),
                    Expanded(
                      child: Text(
                        channel.name.toUpperCase(),
                        maxLines: 2,
                        overflow: .ellipsis,
                        style: Ztv.text(18, weight: FontWeight.w700, height: 1.05),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: _gap),
            Expanded(
              child: FocusableWrapper(
                autoScroll: true,
                disableScale: true,
                delegateFocusBorder: true,
                enableLongPress: true,
                onSelect: onTune,
                onLongPress: onEdit,
                onBack: onBack,
                semanticLabel: vc.channelSemantic(number: channel.number, name: channel.name),
                child: GestureDetector(
                  onTap: onTune,
                  onLongPress: onEdit,
                  child: ZtvBox(
                    tone: nowItem == null ? ZtvTone.cell : toneFor(nowItem),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      mainAxisAlignment: .center,
                      crossAxisAlignment: .stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                nowTitle,
                                maxLines: 1,
                                overflow: .ellipsis,
                                style: Ztv.text(21, weight: FontWeight.w600),
                              ),
                            ),
                            if (left != null) ...[const SizedBox(width: 12), _Muted(left, size: 18)],
                          ],
                        ),
                        if (progress != null) ...[const SizedBox(height: 8), _Progress(progress)],
                        if (!showNext && nextLine != null) ...[const SizedBox(height: 4), _Muted(nextLine, size: 16)],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (showNext) ...[
              const SizedBox(width: _gap),
              SizedBox(
                width: _nextWidth,
                child: ZtvBox(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      nextLine ?? '',
                      maxLines: 2,
                      overflow: .ellipsis,
                      style: Ztv.text(19, weight: FontWeight.w500, color: Ztv.mist),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: _gap),
            SizedBox(
              width: _editWidth,
              child: FocusableWrapper(
                disableScale: true,
                delegateFocusBorder: true,
                onSelect: onEdit,
                onBack: onBack,
                semanticLabel: vc.editNamed(name: channel.name),
                child: GestureDetector(
                  onTap: onEdit,
                  child: const ZtvBox(
                    tone: ZtvTone.bare,
                    padding: EdgeInsets.zero,
                    child: Center(child: Icon(Symbols.edit_rounded, size: 24)),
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

/// A chunky progress bar: yellow on blue, or dark blue in a highlighted box.
class _Progress extends StatelessWidget {
  const _Progress(this.value);

  final double value;

  @override
  Widget build(BuildContext context) {
    final focused = ZtvFocus.of(context);
    return Container(
      height: 10,
      decoration: BoxDecoration(
        color: focused ? const Color(0xFFFFF6C2) : Ztv.navy,
        border: Border.all(color: focused ? Ztv.navy : Ztv.channelLine, width: 2),
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value,
        heightFactor: 1,
        child: ColoredBox(color: focused ? Ztv.channelBottom : Ztv.yellow),
      ),
    );
  }
}
