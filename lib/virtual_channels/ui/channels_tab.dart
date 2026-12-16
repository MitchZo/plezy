import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../i18n/strings.g.dart';
import '../../navigation/home_actions.dart';
import '../../navigation/main_screen_scope.dart';
import '../../navigation/settings_shortcut.dart';
import '../../profiles/active_profile_provider.dart';
import '../../screens/search_screen.dart';
import '../../screens/settings/settings_screen.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_launcher.dart';
import '../hub/rooms.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'channel_editor_screen.dart';
import 'channel_guide_screen.dart';
import 'channel_settings_screen.dart';
import 'on_demand_screen.dart';
import 'share_channels_screen.dart';
import 'ztv_style.dart';

/// The Live TV "Channels" tab: the active profile's virtual channels, one
/// line each (what is on now is in the guide). Select tunes in; the Edit
/// button (or a long press) opens the editor.
class ChannelsTab extends StatefulWidget {
  const ChannelsTab({super.key, this.onNavigateUp, this.onBack, this.home = false});

  final VoidCallback? onNavigateUp;
  final VoidCallback? onBack;

  /// Shown as the app's home screen (Ztv home, no side menu): adds the Ztv
  /// logo, Search, Plezy's own settings and the profile to the actions.
  final bool home;

  @override
  State<ChannelsTab> createState() => ChannelsTabState();
}

class ChannelsTabState extends State<ChannelsTab> {
  final _newChannelFocusNode = FocusNode(debugLabel: 'channels_tab_new');

  @override
  void initState() {
    super.initState();
    unawaited(context.read<VirtualChannelsProvider>().findHub());
    // As the home screen nothing else gives it focus: without this the
    // remote's first press only finds the first row.
    if (widget.home) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // Only when nothing has focus yet (just a screen's focus scope).
        final focused = FocusManager.instance.primaryFocus;
        if (mounted && (focused == null || focused is FocusScopeNode)) focusContent();
      });
    }
  }

  @override
  void dispose() {
    _newChannelFocusNode.dispose();
    super.dispose();
  }

  /// Focus the first row (the "New channel" button).
  void focusContent() => _newChannelFocusNode.requestFocus();

  /// Re-resolve every lineup, e.g. after the libraries changed.
  Future<void> reload() async => context.read<VirtualChannelsProvider>().clearCache();

  Future<void> _tune(VirtualChannel channel) async {
    final tuned = await tuneToChannel(context, channel);
    if (!tuned && mounted) showErrorSnackBar(context, t.virtualChannels.nothingOnNow(channel: channel.name));
  }

  Future<void> _openGuide() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ChannelGuideScreen()));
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

  /// [screen] (one of the side menu's) as a screen of its own: what would
  /// move focus to the side menu (Back, or Left at its edge) closes it.
  static Route<void> _standalone(Widget screen, {RouteSettings? settings}) => MaterialPageRoute<void>(
    settings: settings,
    builder: (context) => MainScreenFocusScope(
      focusSidebar: () => unawaited(Navigator.of(context).maybePop()),
      sideNavigationWidth: 0,
      child: screen,
    ),
  );

  /// "Last backup: 5 weeks ago", or "Never backed up".
  static String _backupAge(DateTime? at) {
    final vc = t.virtualChannels;
    if (at == null) return vc.backupNever;
    final days = DateTime.now().difference(at).inDays;
    if (days < 14) return vc.lastBackupDays(n: days);
    if (days < 60) return vc.lastBackupWeeks(n: days ~/ 7);
    return vc.lastBackupMonths(n: days ~/ 30);
  }

  Future<void> _openEditor([VirtualChannel? channel]) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChannelEditorScreen(channel: channel)));
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<VirtualChannelsProvider>();
    final channels = provider.channels;
    final rooms = provider.rooms.others();
    final vc = t.virtualChannels;
    final actions = <Widget>[
      if (widget.home)
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 4, 4, 18),
          child: Align(alignment: Alignment.centerLeft, child: ZtvBadge(size: 34)),
        ),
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
        icon: Symbols.video_library_rounded,
        label: vc.onDemand,
        onSelect: () => unawaited(
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OnDemandScreen())),
        ),
        onBack: widget.onBack,
      ),
      // No phone copy of the channels for a month: a gentle nudge.
      if (provider.backupSuggested)
        _ActionRow(
          icon: Symbols.backup_rounded,
          label: vc.backUpChannels,
          subtitle: _backupAge(provider.lastBackup),
          tone: ZtvTone.header,
          onSelect: () => unawaited(
            Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShareChannelsScreen())),
          ),
          onBack: widget.onBack,
        ),
      if (widget.home)
        _ActionRow(
          icon: Symbols.search_rounded,
          label: vc.homeSearch,
          onSelect: () => unawaited(Navigator.of(context).push(_standalone(const SearchScreen()))),
          onBack: widget.onBack,
        ),
      _ActionRow(
        icon: Symbols.settings_rounded,
        label: vc.channelSettings,
        onSelect: () => unawaited(_openSettings()),
        onBack: widget.onBack,
      ),
      if (widget.home) ...[
        _ActionRow(
          icon: Symbols.tune_rounded,
          label: vc.homeAppSettings,
          onSelect: () => unawaited(
            Navigator.of(context).push(
              _standalone(const SettingsScreen(), settings: const RouteSettings(name: kSettingsRouteName)),
            ),
          ),
          onBack: widget.onBack,
        ),
        _ActionRow(
          icon: Symbols.account_circle_rounded,
          label: context.watch<ActiveProfileProvider>().active?.displayName ?? vc.homeProfile,
          subtitle: vc.homeSwitchProfile,
          onSelect: () => openProfilePicker(context),
          onBack: widget.onBack,
        ),
      ],
      // What the other TVs in the house have on (with a channel hub).
      if (rooms.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
          child: Text(
            vc.inOtherRooms.toUpperCase(),
            style: Ztv.text(14, weight: FontWeight.w700, color: Ztv.headerLine, letterSpacing: 1),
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

    final listing = <Widget>[
      if (channels.isEmpty)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(vc.intro, style: Ztv.text(16, weight: FontWeight.w500, color: Ztv.mist)),
        )
      else
        for (final channel in channels)
          _ChannelRow(
            channel: channel,
            onTune: () => _tune(channel),
            onEdit: () => _openEditor(channel),
            onBack: widget.onBack,
          ),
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
                children: [...actions, const SizedBox(height: 16), ...listing],
              );
            }
            return Row(
              crossAxisAlignment: .start,
              children: [
                SizedBox(
                  width: 270,
                  child: ListView(padding: const EdgeInsets.fromLTRB(32, 16, 0, 24), children: actions),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(0, 16, 32, 24),
                    children: listing,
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
      padding: const EdgeInsets.only(bottom: 4),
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
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                if (icon case final icon?) ...[Icon(icon, size: 20), const SizedBox(width: 10)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: .start,
                    children: [
                      Text(label, maxLines: 1, overflow: .ellipsis, style: Ztv.text(17, weight: FontWeight.w600)),
                      if (subtitle case final text?) _Muted(text, size: 14),
                    ],
                  ),
                ),
                if (value case final text?) ...[
                  const SizedBox(width: 12),
                  Text(text, style: Ztv.text(17, weight: FontWeight.w700)),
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

const _numberWidth = 84.0;
const _rowHeight = 44.0;
const _editWidth = 44.0;
const _gap = 3.0;

/// A channel on one line: its number, its name (Select tunes in, a long
/// press edits) and an Edit button.
class _ChannelRow extends StatelessWidget {
  const _ChannelRow({
    required this.channel,
    required this.onTune,
    required this.onEdit,
    this.onBack,
  });

  final VirtualChannel channel;
  final VoidCallback onTune;
  final VoidCallback onEdit;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          crossAxisAlignment: .stretch,
          children: [
            SizedBox(
              width: _numberWidth,
              child: ZtvBox(
                tone: ZtvTone.channel,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Center(
                  child: Text(
                    '${channel.number}',
                    maxLines: 1,
                    style: Ztv.text(20, weight: FontWeight.w800, height: 1),
                  ),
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
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        channel.name.toUpperCase(),
                        maxLines: 1,
                        overflow: .ellipsis,
                        style: Ztv.text(17, weight: FontWeight.w700, height: 1, letterSpacing: 0.5),
                      ),
                    ),
                  ),
                ),
              ),
            ),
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
                    child: Center(child: Icon(Symbols.edit_rounded, size: 20)),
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
