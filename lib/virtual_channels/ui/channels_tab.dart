import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_button.dart';
import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../screens/livetv/live_tv_refresh_mixin.dart';
import '../../theme/mono_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/formatters.dart';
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
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      children: [
        _ActionRow(
          focusNode: _newChannelFocusNode,
          icon: Symbols.add_rounded,
          label: t.virtualChannels.newChannel,
          onSelect: () => _openEditor(),
          onNavigateUp: widget.onNavigateUp,
          onBack: widget.onBack,
        ),
        if (channels.isNotEmpty)
          _ActionRow(
            icon: Symbols.calendar_view_week_rounded,
            label: t.virtualChannels.guide,
            onSelect: _openGuide,
            onBack: widget.onBack,
          ),
        _ActionRow(
          icon: Symbols.settings_rounded,
          label: t.virtualChannels.channelSettings,
          onSelect: () => unawaited(_openSettings()),
          onBack: widget.onBack,
        ),
        // What the other TVs in the house have on (with a channel hub).
        if (provider.rooms.others() case final rooms when rooms.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              t.virtualChannels.inOtherRooms,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(color: tokens(context).textMuted),
            ),
          ),
          for (final room in rooms)
            _ActionRow(
              icon: Symbols.tv_rounded,
              label: room.name,
              value: '${room.channelNumber}  ${room.channelName}',
              subtitle: room.title,
              onSelect: () => unawaited(_takeOver(room)),
              onBack: widget.onBack,
            ),
        ],
        const SizedBox(height: 8),
        if (channels.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              t.virtualChannels.intro,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: tokens(context).textMuted),
            ),
          ),
        for (final channel in channels)
          _ChannelRow(
            channel: channel,
            nowNext: _nowNext[channel.id],
            onTune: () => _tune(channel),
            onEdit: () => _openEditor(channel),
            onBack: widget.onBack,
          ),
      ],
    );
  }
}

/// An action above the channel list: New channel, Guide, and settings that
/// show their [value] and what they do.
class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.onSelect,
    this.value,
    this.subtitle,
    this.focusNode,
    this.onNavigateUp,
    this.onBack,
  });

  final IconData icon;
  final String label;
  final String? value;
  final String? subtitle;
  final FocusNode? focusNode;
  final VoidCallback onSelect;
  final VoidCallback? onNavigateUp;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FocusableWrapper(
      focusNode: focusNode,
      autoScroll: true,
      useBackgroundFocus: true,
      disableScale: true,
      onSelect: onSelect,
      onNavigateUp: onNavigateUp,
      onBack: onBack,
      semanticLabel: [label, ?value, ?subtitle].join(', '),
      child: InkWell(
        canRequestFocus: false,
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: .start,
                  children: [
                    Text(label, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: .w600)),
                    if (subtitle case final text?)
                      Text(
                        text,
                        maxLines: 1,
                        overflow: .ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: tokens(context).textMuted),
                      ),
                  ],
                ),
              ),
              if (value case final text?) ...[
                const SizedBox(width: 12),
                Text(text, style: theme.textTheme.bodyLarge),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    required this.channel,
    required this.nowNext,
    required this.onTune,
    required this.onEdit,
    this.onBack,
  });

  final VirtualChannel channel;
  final _NowNext? nowNext;
  final VoidCallback onTune;
  final VoidCallback onEdit;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = tokens(context).textMuted;
    final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    final now = nowNext?.now;
    final nowItem = nowNext?.nowItem;
    final next = nowNext?.next;
    final nextItem = nowNext?.nextItem;

    final String nowLine;
    if (nowNext == null) {
      nowLine = t.virtualChannels.loading;
    } else if (now != null && nowItem != null) {
      final left = now.end.difference(DateTime.now());
      final minutes = left.inMinutes < 1 ? 1 : left.inMinutes;
      nowLine = t.virtualChannels.minutesLeft(title: programTitle(nowItem), minutes: minutes);
    } else {
      nowLine = t.virtualChannels.offAir;
    }
    final nextLine = next != null && nextItem != null
        ? t.virtualChannels.nextAt(
            time: formatClockTime(next.start.toLocal(), is24Hour: is24Hour),
            title: programTitle(nextItem),
          )
        : null;
    final total = now?.entry.duration.inSeconds ?? 0;
    final watched = now == null ? 0 : DateTime.now().difference(now.start).inSeconds + now.entryOffset.inSeconds;
    final double? progress = now == null || total <= 0 ? null : (watched / total).clamp(0.0, 1.0).toDouble();

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: FocusableWrapper(
              autoScroll: true,
              useBackgroundFocus: true,
              disableScale: true,
              enableLongPress: true,
              onSelect: onTune,
              onLongPress: onEdit,
              onBack: onBack,
              semanticLabel: t.virtualChannels.channelSemantic(number: channel.number, name: channel.name),
              child: InkWell(
                canRequestFocus: false,
                onTap: onTune,
                onLongPress: onEdit,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          '${channel.number}',
                          style: theme.textTheme.titleLarge?.copyWith(color: muted, fontWeight: .w700),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: .start,
                          children: [
                            Text(
                              channel.name,
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: .w600),
                              maxLines: 1,
                              overflow: .ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(nowLine, style: theme.textTheme.bodyMedium, maxLines: 1, overflow: .ellipsis),
                            if (progress != null) ...[
                              const SizedBox(height: 6),
                              LinearProgressIndicator(value: progress, minHeight: 3),
                            ],
                            if (nextLine != null) ...[
                              const SizedBox(height: 4),
                              Text(
                                nextLine,
                                style: theme.textTheme.bodySmall?.copyWith(color: muted),
                                maxLines: 1,
                                overflow: .ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FocusableButton(
            onPressed: onEdit,
            onBack: onBack,
            useBackgroundFocus: true,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Icon(Symbols.edit_rounded, semanticLabel: t.virtualChannels.editNamed(name: channel.name)),
            ),
          ),
        ],
      ),
    );
  }
}
