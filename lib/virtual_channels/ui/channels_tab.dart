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
import '../../utils/platform_detector.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_launcher.dart';
import '../channel_schedule.dart';
import '../hub/channel_hub.dart';
import '../program_title.dart';
import '../virtual_channel.dart';
import '../virtual_channel_service.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart';
import 'channel_guide_screen.dart';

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

  String _hubValue(VirtualChannelsProvider provider) {
    final vc = t.virtualChannels;
    return switch (provider.hubStatus) {
      HubStatus.off => vc.off,
      HubStatus.searching => vc.hubSearching,
      HubStatus.connected => vc.hubConnected(address: provider.hubAddress ?? ''),
      HubStatus.unreachable => vc.hubUnreachable,
      HubStatus.notFound => vc.hubNotFound,
    };
  }

  Future<void> _chooseHub(VirtualChannelsProvider provider) async {
    final vc = t.virtualChannels;
    final choice = await showOptionPickerDialog<String>(
      context,
      title: vc.hub,
      options: [
        (icon: Symbols.travel_explore_rounded, label: vc.hubAutomatic, value: 'auto'),
        (icon: Symbols.edit_rounded, label: vc.hubEnterAddress, value: 'address'),
        (icon: Symbols.block_rounded, label: vc.hubTurnOff, value: 'off'),
      ],
    );
    if (choice == null || !mounted) return;
    final HubSetting setting;
    switch (choice) {
      case 'auto':
        setting = HubSetting.automatic;
      case 'off':
        setting = HubSetting.off;
      default:
        final current = provider.hubSetting;
        final address = await showTextInputDialog(
          context,
          title: vc.hubEnterAddress,
          labelText: vc.hubAddressLabel,
          hintText: '192.168.1.20',
          initialValue: current is HubAddress ? current.address : provider.hubAddress,
          keyboardType: TextInputType.url,
          validator: (value) => HubAddress(value).uri == null ? vc.hubAddressInvalid : null,
        );
        if (address == null || !mounted) return;
        setting = HubAddress(address.trim());
    }
    await provider.setHubSetting(setting);
    if (!mounted) return;
    if (setting is! HubOff && provider.hubStatus != HubStatus.connected) {
      showErrorSnackBar(context, vc.hubNotFoundDetail);
    }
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
        if (channels.isNotEmpty)
          _ActionRow(
            icon: Symbols.bolt_rounded,
            label: t.virtualChannels.quickStart,
            value: provider.quickStart ? t.virtualChannels.on : t.virtualChannels.off,
            description: t.virtualChannels.quickStartDescription,
            onSelect: () => unawaited(provider.setQuickStart(!provider.quickStart)),
            onBack: widget.onBack,
          ),
        _ActionRow(
          icon: Symbols.hub_rounded,
          label: t.virtualChannels.hub,
          value: _hubValue(provider),
          description: t.virtualChannels.hubDescription,
          onSelect: () => unawaited(_chooseHub(provider)),
          onBack: widget.onBack,
        ),
        if (channels.isNotEmpty && PlatformDetector.isAppleTV())
          _ActionRow(
            icon: Symbols.tv_rounded,
            label: t.virtualChannels.keepDisplayMode,
            value: provider.keepDisplayMode ? t.virtualChannels.on : t.virtualChannels.off,
            description: t.virtualChannels.keepDisplayModeDescription,
            onSelect: () => unawaited(provider.setKeepDisplayMode(!provider.keepDisplayMode)),
            onBack: widget.onBack,
          ),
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
    this.description,
    this.focusNode,
    this.onNavigateUp,
    this.onBack,
  });

  final IconData icon;
  final String label;
  final String? value;
  final String? description;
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
      semanticLabel: [label, ?value, ?description].join(', '),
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
                    if (description case final text?) ...[
                      const SizedBox(height: 2),
                      Text(text, style: theme.textTheme.bodySmall?.copyWith(color: tokens(context).textMuted)),
                    ],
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
