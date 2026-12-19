/// Saves each profile's virtual channels (or the channels shared through the
/// channel hub), each channel's playout state, and the channel settings of
/// the device.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../media/media_item.dart';
import '../utils/app_logger.dart';
import 'channel_files.dart';
import 'channel_schedule.dart';
import 'hub/channel_hub.dart';
import 'hub/hub_client.dart';
import 'lineup_snapshot.dart';
import 'virtual_channel.dart';

enum ChannelStartup { picker, guide, lastChannel }

/// Per-profile channel list and per-channel playout state, stored as JSON in
/// shared preferences; or, with a channel [hub] in use, one list and one
/// playout state per channel shared by every TV, with a copy kept here for
/// when the hub does not answer.
///
/// Kept out of the Drift database on purpose: no schema migration, no code
/// generation, and nothing else in the app reads it.
class VirtualChannelStore {
  VirtualChannelStore({Future<SharedPreferences> Function()? prefs, this.hub, ChannelFiles? files})
    : _prefs = prefs ?? SharedPreferences.getInstance,
      _files = files ?? ChannelFiles();

  final Future<SharedPreferences> Function() _prefs;

  /// Where the channel lists and playout states are kept: tvOS ends an app
  /// whose preferences pass about 1 MB, which 100 large channels would. The
  /// small settings stay in preferences.
  final ChannelFiles _files;

  /// Where channels are shared between TVs, when there is one.
  final ChannelHub? hub;

  static const _channelsPrefix = 'virtual_channels.v1.';
  static const _playoutPrefix = 'virtual_channels.v1.playout.';
  static const _hubChannelsKey = 'virtual_channels.v1.hub_copy.channels';
  static const _hubPlayoutPrefix = 'virtual_channels.v1.hub_copy.playout.';

  static const _channelsPath = 'channels';
  static String _playoutPath(String channelId) => 'playout/$channelId';

  bool get _shared => hub?.inUse ?? false;

  /// The channels: the hub's when one is in use, otherwise [profileId]'s,
  /// sorted by channel number. A corrupt entry is logged and treated as no
  /// channels rather than breaking startup.
  Future<List<VirtualChannel>> load(String profileId) async {
    if (!_shared) return _loadLocal(profileId);
    final transport = hub!.transport;
    if (transport != null) {
      try {
        await _pushOfflineEdits(transport);
        final doc = await transport.get(_channelsPath);
        if (doc == null) return await _adopt(profileId, transport);
        final channels = _decode(doc.value, 'the hub');
        await _saveHubCopy(doc.rev, channels, edited: false);
        return channels;
      } on HubUnavailable {
        hub!.markUnreachable();
      }
    }
    return (await _loadHubCopy())?.channels ?? const [];
  }

  Future<List<VirtualChannel>> _loadLocal(String profileId) async {
    final raw = await _readBig('$_channelsPrefix$profileId');
    if (raw == null || raw.isEmpty) return const [];
    try {
      return _decode(jsonDecode(raw), profileId);
    } catch (e, st) {
      appLogger.w('Virtual channels: stored list for $profileId is unreadable', error: e, stackTrace: st);
      return const [];
    }
  }

  static List<VirtualChannel> _decode(Object? decoded, String source) {
    if (decoded is! List) return const [];
    try {
      return [
        for (final entry in decoded)
          if (entry is Map) VirtualChannel.fromJson(entry.cast<String, Object?>()),
      ]..sort((a, b) => a.number.compareTo(b.number));
    } catch (e, st) {
      appLogger.w('Virtual channels: channel list from $source is unreadable', error: e, stackTrace: st);
      return const [];
    }
  }

  static List<Object?> _encode(List<VirtualChannel> channels) => [for (final channel in channels) channel.toJson()];

  /// The hub has no channels yet: give it this TV's, with their playout
  /// state, so rotations carry on. Another TV may beat it to it; then that
  /// TV's channels are the ones shared.
  Future<List<VirtualChannel>> _adopt(String profileId, HubTransport transport) async {
    final mine = await _loadLocal(profileId);
    switch (await transport.put(_channelsPath, _encode(mine), ifRev: 0)) {
      case HubWritten(:final rev):
        hub!.noteOwnWrite(_channelsPath, rev);
        await _saveHubCopy(rev, mine, edited: false);
        for (final channel in mine) {
          final state = await _loadLocalPlayout(profileId, channel.id);
          if (state == null) continue;
          final path = _playoutPath(channel.id);
          if (await transport.put(path, state.toJson(), ifRev: 0) case HubWritten(rev: final playoutRev)) {
            hub!.noteOwnWrite(path, playoutRev);
          }
        }
        appLogger.i('Virtual channels: shared ${mine.length} channels with the channel hub');
        return mine;
      case HubConflict(:final current):
        final channels = current == null ? const <VirtualChannel>[] : _decode(current.value, 'the hub');
        await _saveHubCopy(current?.rev ?? 0, channels, edited: false);
        return channels;
    }
  }

  /// Edits made while the hub did not answer: sent when it answers again,
  /// unless another TV changed the channels in the meantime (theirs win).
  Future<void> _pushOfflineEdits(HubTransport transport) async {
    final copy = await _loadHubCopy();
    if (copy == null || !copy.edited) return;
    switch (await transport.put(_channelsPath, _encode(copy.channels), ifRev: copy.rev)) {
      case HubWritten(:final rev):
        hub!.noteOwnWrite(_channelsPath, rev);
        await _saveHubCopy(rev, copy.channels, edited: false);
      case HubConflict():
        appLogger.w(
          'Virtual channels: edits made while the hub was away were dropped; another TV changed the channels',
        );
        await _saveHubCopy(copy.rev, copy.channels, edited: false);
    }
  }

  Future<void> save(String profileId, List<VirtualChannel> channels) async {
    if (_shared) {
      await _editShared((_) => channels);
      return;
    }
    await _saveLocal(profileId, channels);
  }

  Future<void> _saveLocal(String profileId, List<VirtualChannel> channels) async {
    await _writeBig('$_channelsPrefix$profileId', jsonEncode(_encode(channels)));
  }

  /// Change the hub's channel list with [change], retrying when another TV
  /// changed it at the same moment. When the hub does not answer, the change
  /// is made to this TV's copy and sent later.
  Future<List<VirtualChannel>> _editShared(List<VirtualChannel> Function(List<VirtualChannel>) change) async {
    final transport = hub!.transport;
    if (transport != null) {
      try {
        var doc = await transport.get(_channelsPath);
        for (var attempt = 0; attempt < 8; attempt++) {
          final next = [...change(doc == null ? const [] : _decode(doc.value, 'the hub'))]
            ..sort((a, b) => a.number.compareTo(b.number));
          switch (await transport.put(_channelsPath, _encode(next), ifRev: doc?.rev ?? 0)) {
            case HubWritten(:final rev):
              hub!.noteOwnWrite(_channelsPath, rev);
              await _saveHubCopy(rev, next, edited: false);
              return next;
            case HubConflict(:final current):
              doc = current;
          }
        }
      } on HubUnavailable {
        hub!.markUnreachable();
      }
    }
    final copy = await _loadHubCopy();
    final next = [...change(copy?.channels ?? const [])]..sort((a, b) => a.number.compareTo(b.number));
    await _saveHubCopy(copy?.rev ?? 0, next, edited: true);
    return next;
  }

  /// Insert or replace [channel] (matched by id). Its playout state is kept,
  /// so editing a channel never restarts its rotations.
  Future<List<VirtualChannel>> upsert(String profileId, VirtualChannel channel) async {
    List<VirtualChannel> apply(List<VirtualChannel> current) {
      final channels = [...current];
      final index = channels.indexWhere((c) => c.id == channel.id);
      if (index >= 0) {
        channels[index] = channel;
      } else {
        channels.add(channel);
      }
      return channels;
    }

    if (_shared) return _editShared(apply);
    final channels = apply(await _loadLocal(profileId))..sort((a, b) => a.number.compareTo(b.number));
    await _saveLocal(profileId, channels);
    return channels;
  }

  /// Delete [channelId] and its playout state.
  Future<List<VirtualChannel>> remove(String profileId, String channelId) async {
    List<VirtualChannel> apply(List<VirtualChannel> current) => [...current]..removeWhere((c) => c.id == channelId);

    if (_shared) {
      final channels = await _editShared(apply);
      final transport = hub!.transport;
      try {
        if (await transport?.delete(_playoutPath(channelId)) case HubWritten(:final rev)) {
          hub!.noteOwnWrite(_playoutPath(channelId), rev);
        }
      } on HubUnavailable {
        hub!.markUnreachable();
      }
      await _removeBig('$_hubPlayoutPrefix$channelId');
      return channels;
    }
    final channels = apply(await _loadLocal(profileId));
    await _saveLocal(profileId, channels);
    await _removeBig(_playoutKey(profileId, channelId));
    return channels;
  }

  Future<PlayoutState?> loadPlayout(String profileId, String channelId) async =>
      (await loadPlayoutEntry(profileId, channelId)).state;

  /// [channelId]'s playout state, with the hub revision to pass to
  /// [savePlayoutIf] (null when the state is not from the hub).
  Future<({PlayoutState? state, int? rev})> loadPlayoutEntry(String profileId, String channelId) async {
    if (!_shared) return (state: await _loadLocalPlayout(profileId, channelId), rev: null);
    final transport = hub!.transport;
    if (transport != null) {
      try {
        final doc = await transport.get(_playoutPath(channelId));
        final state = doc == null ? null : _decodePlayout(doc.value, channelId);
        if (state != null) await _saveHubPlayoutCopy(channelId, state);
        return (state: state, rev: doc?.rev ?? 0);
      } on HubUnavailable {
        hub!.markUnreachable();
      }
    }
    final raw = await _readBig('$_hubPlayoutPrefix$channelId');
    return (state: raw == null ? null : _decodePlayout(jsonDecode(raw), channelId), rev: null);
  }

  Future<void> savePlayout(String profileId, String channelId, PlayoutState state) async {
    await savePlayoutIf(profileId, channelId, state);
  }

  /// Save [state]. With a [rev] from [loadPlayoutEntry], only when no other
  /// TV saved a newer state since; returns false when one did, so the caller
  /// can start again from theirs.
  Future<bool> savePlayoutIf(String profileId, String channelId, PlayoutState state, {int? rev}) async {
    if (!_shared) {
      await _writeBig(_playoutKey(profileId, channelId), jsonEncode(state.toJson()));
      return true;
    }
    final transport = hub!.transport;
    if (transport != null && rev != null) {
      try {
        switch (await transport.put(_playoutPath(channelId), state.toJson(), ifRev: rev)) {
          case HubWritten(rev: final written):
            hub!.noteOwnWrite(_playoutPath(channelId), written);
          case HubConflict():
            return false;
        }
      } on HubUnavailable {
        hub!.markUnreachable();
      }
    }
    await _saveHubPlayoutCopy(channelId, state);
    return true;
  }

  Future<PlayoutState?> _loadLocalPlayout(String profileId, String channelId) async {
    final raw = await _readBig(_playoutKey(profileId, channelId));
    if (raw == null || raw.isEmpty) return null;
    return _decodePlayout(jsonDecode(raw), channelId);
  }

  static PlayoutState? _decodePlayout(Object? json, String channelId) {
    try {
      return PlayoutState.fromJson(json);
    } catch (e, st) {
      appLogger.w('Virtual channels: playout state of $channelId is unreadable', error: e, stackTrace: st);
      return null;
    }
  }

  Future<void> _saveHubPlayoutCopy(String channelId, PlayoutState state) async {
    await _writeBig('$_hubPlayoutPrefix$channelId', jsonEncode(state.toJson()));
  }

  Future<({int rev, List<VirtualChannel> channels, bool edited})?> _loadHubCopy() async {
    final raw = await _readBig(_hubChannelsKey);
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map;
      return (
        rev: (json['rev'] as num).toInt(),
        channels: _decode(json['channels'], 'the hub copy'),
        edited: json['edited'] == true,
      );
    } catch (e, st) {
      appLogger.w('Virtual channels: the copy of the hub channels is unreadable', error: e, stackTrace: st);
      return null;
    }
  }

  Future<void> _saveHubCopy(int rev, List<VirtualChannel> channels, {required bool edited}) async {
    await _writeBig(
      _hubChannelsKey,
      jsonEncode({'rev': rev, 'channels': _encode(channels), if (edited) 'edited': true}),
    );
  }

  /// A lineup another TV resolved and shared, with when it did, or null
  /// (also when the hub does not answer).
  Future<({List<MediaItem> items, DateTime at})?> loadSharedLineup(String key) async {
    final transport = hub?.transport;
    if (transport == null) return null;
    try {
      final doc = await transport.get(_lineupPath(key));
      return _decodeLineup(doc?.value, key);
    } on HubUnavailable {
      hub!.markUnreachable();
    } catch (e, st) {
      appLogger.w('Virtual channels: a shared lineup is unreadable', error: e, stackTrace: st);
    }
    return null;
  }

  /// Share a lineup this TV resolved, so the other TVs need not.
  Future<void> saveSharedLineup(String key, List<MediaItem> items, DateTime at) async {
    final transport = hub?.transport;
    if (transport == null) return;
    try {
      final path = _lineupPath(key);
      if (await transport.put(path, _encodeLineup(key, items, at)) case HubWritten(:final rev)) {
        hub!.noteOwnWrite(path, rev);
      }
    } on HubUnavailable {
      hub!.markUnreachable();
    } catch (e, st) {
      appLogger.w('Virtual channels: could not share a lineup', error: e, stackTrace: st);
    }
  }

  /// This TV's own copy of a lineup: what it shows when the hub and the
  /// servers don't answer, and while a fresh one loads.
  Future<({List<MediaItem> items, DateTime at})?> loadLocalLineup(String key) async {
    final raw = await _files.read(_lineupFile(key));
    if (raw == null) return null;
    try {
      return _decodeLineup(jsonDecode(raw), key);
    } catch (e) {
      appLogger.d('Virtual channels: a saved lineup is unreadable', error: e);
      return null;
    }
  }

  Future<void> saveLocalLineup(String key, List<MediaItem> items, DateTime at) async {
    await _files.write(_lineupFile(key), jsonEncode(_encodeLineup(key, items, at)));
  }

  /// Delete this TV's copies of lineups no channel has used for a month.
  Future<void> tidyLocalLineups() => _files.prune('lineups', const Duration(days: 30));

  static Map<String, Object?> _encodeLineup(String key, List<MediaItem> items, DateTime at) => {
    'key': key,
    'at': at.millisecondsSinceEpoch,
    'items': [for (final item in items) compactItemJson(item)],
  };

  static ({List<MediaItem> items, DateTime at})? _decodeLineup(Object? value, String key) {
    if (value is! Map || value['key'] != key) return null;
    final items = [
      for (final item in value['items'] as List)
        if (item is Map) MediaItem.fromJson(item.cast<String, dynamic>()),
    ];
    return (items: items, at: DateTime.fromMillisecondsSinceEpoch((value['at'] as num).toInt()));
  }

  static String _lineupFile(String key) => 'lineups/${sha1.convert(utf8.encode(key))}.json';

  /// A large value saved under [key]: from its file, or from preferences
  /// where an older version kept it (then moved to a file).
  Future<String?> _readBig(String key) async {
    final fromFile = await _files.read(_fileFor(key));
    if (fromFile != null) return fromFile;
    final prefs = await _prefs();
    final legacy = prefs.getString(key);
    if (legacy != null && await _files.write(_fileFor(key), legacy)) await prefs.remove(key);
    return legacy;
  }

  /// Save a large value: in its file, or in preferences only when files
  /// can't be written here.
  Future<void> _writeBig(String key, String value) async {
    final prefs = await _prefs();
    if (await _files.write(_fileFor(key), value)) {
      if (prefs.containsKey(key)) await prefs.remove(key);
    } else {
      await _files.delete(_fileFor(key));
      await prefs.setString(key, value);
    }
  }

  Future<void> _removeBig(String key) async {
    await _files.delete(_fileFor(key));
    await (await _prefs()).remove(key);
  }

  static String _fileFor(String key) => 'store/${key.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.json';

  static String _lineupPath(String key) => 'lineup/${sha1.convert(utf8.encode(key)).toString()}';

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

  static const _lastBackupKey = 'virtual_channels.v1.last_backup';

  /// When this TV last handed a phone its channel file (a backup kept away
  /// from the hub), or null.
  Future<DateTime?> loadLastBackup() async {
    final ms = (await _prefs()).getInt(_lastBackupKey);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> saveLastBackup(DateTime at) async {
    await (await _prefs()).setInt(_lastBackupKey, at.millisecondsSinceEpoch);
  }

  static const _ztvHomeKey = 'virtual_channels.v1.ztv_home';

  /// Ztv as the home screen in place of Plezy's side menu (on by default).
  Future<bool> loadZtvHome() async => (await _prefs()).getBool(_ztvHomeKey) ?? true;

  Future<void> saveZtvHome(bool value) async {
    await (await _prefs()).setBool(_ztvHomeKey, value);
  }

  static const _openToGuideKey = 'virtual_channels.v1.open_to_guide';

  static const _startupKey = 'virtual_channels.v1.startup';

  Future<ChannelStartup> loadStartup() async {
    final prefs = await _prefs();
    final saved = prefs.getString(_startupKey);
    return ChannelStartup.values.where((mode) => mode.name == saved).firstOrNull ??
        (prefs.getBool(_openToGuideKey) == true ? ChannelStartup.guide : ChannelStartup.picker);
  }

  Future<void> saveStartup(ChannelStartup mode) async {
    await (await _prefs()).setString(_startupKey, mode.name);
  }

  Future<String?> loadLastChannel(String profileId) async =>
      (await _prefs()).getString('virtual_channels.v1.last_channel.$profileId');

  Future<void> saveLastChannel(String profileId, String id) async {
    await (await _prefs()).setString('virtual_channels.v1.last_channel.$profileId', id);
  }
}

/// The number for a new channel: one past the highest number in use, or
/// [first] when there are no channels yet.
int nextFreeChannelNumber(List<VirtualChannel> channels, {int first = 101}) {
  if (channels.isEmpty) return first;
  var highest = channels.first.number;
  for (final c in channels) {
    if (c.number > highest) highest = c.number;
  }
  return highest + 1;
}
