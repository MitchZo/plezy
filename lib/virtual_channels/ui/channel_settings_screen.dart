/// Channel settings that are set once and left: Quick start, the channel hub,
/// and on Apple TV, Keep display mode. They change at once; Back just leaves.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../i18n/strings.g.dart';
import '../../utils/dialogs.dart';
import '../../utils/platform_detector.dart';
import '../../utils/snackbar_helper.dart';
import '../hub/channel_hub.dart';
import '../virtual_channel_store.dart';
import '../virtual_channels_provider.dart';
import 'editor_widgets.dart';
import 'share_channels_screen.dart';

class ChannelSettingsScreen extends StatefulWidget {
  const ChannelSettingsScreen({super.key});

  @override
  State<ChannelSettingsScreen> createState() => _ChannelSettingsScreenState();
}

class _ChannelSettingsScreenState extends State<ChannelSettingsScreen> {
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

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final provider = context.watch<VirtualChannelsProvider>();
    return EditorPage(
      title: vc.channelSettings,
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          SettingRow(
            icon: Symbols.hub_rounded,
            title: vc.hub,
            value: _hubValue(provider),
            subtitle: vc.hubDescription,
            autofocus: true,
            onSelect: () => unawaited(_chooseHub(provider)),
          ),
          SettingRow(
            icon: Symbols.bolt_rounded,
            title: vc.quickStart,
            value: provider.quickStart ? vc.on : vc.off,
            subtitle: vc.quickStartDescription,
            onSelect: () => unawaited(provider.setQuickStart(!provider.quickStart)),
          ),
          SettingRow(
            icon: Symbols.live_tv_rounded,
            title: vc.ztvHome,
            value: provider.ztvHome ? vc.on : vc.off,
            subtitle: vc.ztvHomeDescription,
            onSelect: () => unawaited(provider.setZtvHome(!provider.ztvHome)),
          ),
          SettingRow(
            icon: Symbols.calendar_view_week_rounded,
            title: vc.channelStartup,
            value: switch (provider.startup) {
              ChannelStartup.picker => vc.channelPicker,
              ChannelStartup.guide => vc.guide,
              ChannelStartup.lastChannel => vc.lastChannel,
            },
            onSelect: () async {
              final choice = await showOptionPickerDialog<ChannelStartup>(
                context,
                title: vc.channelStartup,
                options: [
                  (icon: Symbols.live_tv_rounded, label: vc.channelPicker, value: ChannelStartup.picker),
                  (icon: Symbols.calendar_view_week_rounded, label: vc.guide, value: ChannelStartup.guide),
                  (icon: Symbols.play_arrow_rounded, label: vc.lastChannel, value: ChannelStartup.lastChannel),
                ],
              );
              if (mounted && choice != null) await provider.setStartup(choice);
            },
          ),
          SettingRow(
            icon: Symbols.qr_code_rounded,
            title: vc.shareChannels,
            subtitle: vc.shareChannelsDescription,
            onSelect: () => unawaited(
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ShareChannelsScreen())),
            ),
          ),
          if (PlatformDetector.isAppleTV())
            SettingRow(
              icon: Symbols.tv_rounded,
              title: vc.keepDisplayMode,
              value: provider.keepDisplayMode ? vc.on : vc.off,
              subtitle: vc.keepDisplayModeDescription,
              onSelect: () => unawaited(provider.setKeepDisplayMode(!provider.keepDisplayMode)),
            ),
        ],
      ),
    );
  }
}
