/// Saves each profile's virtual channels, each channel's playout state, and
/// the channel settings of the device.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_logger.dart';
import 'channel_schedule.dart';
import 'virtual_channel.dart';

/// Per-profile channel list and per-channel playout state, stored as JSON in
/// shared preferences.
///
/// Kept out of the Drift database on purpose: no schema migration, no code
/// generation, and nothing else in the app reads it.
class VirtualChannelStore {
  VirtualChannelStore({Future<SharedPreferences> Function()? prefs})
    : _prefs = prefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefs;

  static const _channelsPrefix = 'virtual_channels.v1.';
  static const _playoutPrefix = 'virtual_channels.v1.playout.';

  /// Channels for [profileId], sorted by channel number. A corrupt entry is
  /// logged and treated as no channels rather than breaking startup.
  Future<List<VirtualChannel>> load(String profileId) async {
    final raw = (await _prefs()).getString('$_channelsPrefix$profileId');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map) VirtualChannel.fromJson(entry.cast<String, Object?>()),
      ]..sort((a, b) => a.number.compareTo(b.number));
    } catch (e, st) {
      appLogger.w('Virtual channels: stored list for $profileId is unreadable', error: e, stackTrace: st);
      return const [];
    }
  }

  Future<void> save(String profileId, List<VirtualChannel> channels) async {
    final encoded = jsonEncode([for (final channel in channels) channel.toJson()]);
    await (await _prefs()).setString('$_channelsPrefix$profileId', encoded);
  }

  /// Insert or replace [channel] (matched by id). Its playout state is kept,
  /// so editing a channel never restarts its rotations.
  Future<List<VirtualChannel>> upsert(String profileId, VirtualChannel channel) async {
    final channels = [...await load(profileId)];
    final index = channels.indexWhere((c) => c.id == channel.id);
    if (index >= 0) {
      channels[index] = channel;
    } else {
      channels.add(channel);
    }
    channels.sort((a, b) => a.number.compareTo(b.number));
    await save(profileId, channels);
    return channels;
  }

  /// Delete [channelId] and its playout state.
  Future<List<VirtualChannel>> remove(String profileId, String channelId) async {
    final channels = [...await load(profileId)]..removeWhere((c) => c.id == channelId);
    await save(profileId, channels);
    await (await _prefs()).remove(_playoutKey(profileId, channelId));
    return channels;
  }

  Future<PlayoutState?> loadPlayout(String profileId, String channelId) async {
    final raw = (await _prefs()).getString(_playoutKey(profileId, channelId));
    if (raw == null || raw.isEmpty) return null;
    try {
      return PlayoutState.fromJson(jsonDecode(raw));
    } catch (e, st) {
      appLogger.w('Virtual channels: playout state of $channelId is unreadable', error: e, stackTrace: st);
      return null;
    }
  }

  Future<void> savePlayout(String profileId, String channelId, PlayoutState state) async {
    await (await _prefs()).setString(_playoutKey(profileId, channelId), jsonEncode(state.toJson()));
  }

  String _playoutKey(String profileId, String channelId) => '$_playoutPrefix$profileId.$channelId';

  static const _quickStartKey = 'virtual_channels.v1.quick_start';

  /// Whether channels favor copies that start quickly over the best picture.
  /// Kept for the whole device: it is about this device's connection.
  Future<bool> loadQuickStart() async => (await _prefs()).getBool(_quickStartKey) ?? false;

  Future<void> saveQuickStart(bool value) async {
    await (await _prefs()).setBool(_quickStartKey, value);
  }

  static const _keepDisplayModeKey = 'virtual_channels.v1.keep_display_mode';

  /// Whether the TV keeps its display mode on channels. Kept for the whole
  /// device: it is about this device's TV.
  Future<bool> loadKeepDisplayMode() async => (await _prefs()).getBool(_keepDisplayModeKey) ?? false;

  Future<void> saveKeepDisplayMode(bool value) async {
    await (await _prefs()).setBool(_keepDisplayModeKey, value);
  }
}

/// The number for a new channel: one past the highest number in use, or
/// [first] when there are no channels yet.
int nextFreeChannelNumber(List<VirtualChannel> channels, {int first = 101}) {
  var highest = first - 1;
  for (final c in channels) {
    if (c.number > highest) highest = c.number;
  }
  return highest + 1;
}
