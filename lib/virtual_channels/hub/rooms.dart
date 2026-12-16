/// What every TV in the house is watching, through the channel hub: each TV
/// writes what it has on to `device/<id>`, and can ask another to stop by
/// writing `command/<id>`.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../utils/app_logger.dart';
import '../../utils/device_identity.dart';
import 'channel_hub.dart';
import 'hub_client.dart';

/// What one TV has on.
class RoomStatus {
  const RoomStatus({
    required this.id,
    required this.name,
    required this.channelId,
    required this.channelNumber,
    required this.channelName,
    required this.title,
    required this.until,
  });

  final String id;

  /// The TV's name, e.g. "Living Room".
  final String name;
  final String channelId;
  final int channelNumber;
  final String channelName;

  /// The program on now.
  final String title;

  /// When that program ends; after it, with no word from the TV, it is taken
  /// to be off.
  final DateTime until;

  Map<String, Object?> toJson() => {
    'name': name,
    'channelId': channelId,
    'channelNumber': channelNumber,
    'channelName': channelName,
    'title': title,
    'until': until.toUtc().millisecondsSinceEpoch,
  };

  static RoomStatus? fromJson(String id, Object? json) {
    if (json is! Map) return null;
    try {
      return RoomStatus(
        id: id,
        name: json['name'] as String,
        channelId: json['channelId'] as String,
        channelNumber: (json['channelNumber'] as num).toInt(),
        channelName: json['channelName'] as String,
        title: json['title'] as String,
        until: DateTime.fromMillisecondsSinceEpoch((json['until'] as num).toInt(), isUtc: true).toLocal(),
      );
    } catch (_) {
      return null;
    }
  }
}

class HouseholdRooms extends ChangeNotifier {
  HouseholdRooms(
    this._hub, {
    Future<SharedPreferences> Function()? prefs,
    Future<String?> Function()? deviceName,
    DateTime Function()? now,
    String? deviceId,
  }) : _id = deviceId,
       _prefs = prefs ?? SharedPreferences.getInstance,
       _deviceName = deviceName ?? (() async => (await DeviceIdentityService.resolve()).deviceName),
       _now = now ?? DateTime.now;

  final ChannelHub _hub;
  final Future<SharedPreferences> Function() _prefs;
  final Future<String?> Function() _deviceName;
  final DateTime Function() _now;

  /// A stop request older than this is ignored (the TV was asleep).
  static const _commandLife = Duration(minutes: 2);
  static const _idKey = 'virtual_channels.v1.device_id';

  String? _id;
  final Map<String, RoomStatus> _rooms = {};
  VoidCallback? _stop;

  /// This TV's id on the hub, made once and kept.
  Future<String> id() async {
    final known = _id;
    if (known != null) return known;
    final prefs = await _prefs();
    final id = prefs.getString(_idKey) ?? const Uuid().v4();
    await prefs.setString(_idKey, id);
    return _id = id;
  }

  /// What the other TVs have on now, by name. (This TV's own status is
  /// left out once its id is known, which [refresh] and every read make sure
  /// of: after a restart it would otherwise show up as another TV.)
  List<RoomStatus> others() {
    final now = _now();
    return [
      for (final room in _rooms.values)
        if (room.id != _id && room.until.isAfter(now)) room,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  /// Tell the other TVs what this one has on. [stop] closes the player here
  /// when another TV takes the channel over.
  Future<void> watching({
    required String channelId,
    required int channelNumber,
    required String channelName,
    required String title,
    required DateTime until,
    VoidCallback? stop,
  }) async {
    _stop = stop;
    final name = (await _deviceName())?.trim();
    await _publish(
      RoomStatus(
        id: await id(),
        name: name == null || name.isEmpty ? 'Apple TV' : name,
        channelId: channelId,
        channelNumber: channelNumber,
        channelName: channelName,
        title: title,
        until: until,
      ),
    );
  }

  /// The player here closed: this TV has nothing on.
  Future<void> stopped() async {
    _stop = null;
    final transport = _hub.transport;
    if (transport == null) return;
    try {
      final path = 'device/${await id()}';
      final doc = await transport.get(path);
      final status = RoomStatus.fromJson(path, doc?.value);
      if (status == null) return;
      final off = RoomStatus(
        id: status.id,
        name: status.name,
        channelId: status.channelId,
        channelNumber: status.channelNumber,
        channelName: status.channelName,
        title: status.title,
        until: _now(),
      );
      if (await transport.put(path, off.toJson()) case HubWritten(:final rev)) _hub.noteOwnWrite(path, rev);
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }

  Future<void> _publish(RoomStatus status) async {
    final transport = _hub.transport;
    if (transport == null) return;
    try {
      final path = 'device/${status.id}';
      if (await transport.put(path, status.toJson()) case HubWritten(:final rev)) _hub.noteOwnWrite(path, rev);
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }

  /// Ask [room]'s TV to close its player, when this TV takes its channel
  /// over.
  Future<void> askToStop(RoomStatus room) async {
    final transport = _hub.transport;
    if (transport == null) return;
    try {
      final path = 'command/${room.id}';
      final value = {'type': 'stop', 'from': await id(), 'at': _now().toUtc().millisecondsSinceEpoch};
      if (await transport.put(path, value) case HubWritten(:final rev)) _hub.noteOwnWrite(path, rev);
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }

  /// Follow what the other TVs write to the hub.
  Future<void> onChange(HubChange change) async {
    if (change.path == '*') return refresh();
    if (change.path.startsWith('device/')) return _read(change.path);
    if (change.path == 'command/${await id()}' && !change.deleted) return _obey(change.path);
  }

  /// Read every TV's status (after connecting, or when the hub lost track).
  Future<void> refresh() async {
    final transport = _hub.transport;
    if (transport == null) return;
    await id();
    try {
      final paths = [
        for (final change in (await transport.changes(0)).changes)
          if (change.path.startsWith('device/') && !change.deleted) change.path,
      ];
      for (final path in paths) {
        await _read(path, notify: false);
      }
      notifyListeners();
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }

  Future<void> _read(String path, {bool notify = true}) async {
    final transport = _hub.transport;
    if (transport == null) return;
    await id();
    try {
      final id = path.substring('device/'.length);
      final status = RoomStatus.fromJson(id, (await transport.get(path))?.value);
      if (status == null) {
        _rooms.remove(id);
      } else {
        _rooms[id] = status;
      }
      if (notify) notifyListeners();
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }

  Future<void> _obey(String path) async {
    final transport = _hub.transport;
    if (transport == null) return;
    try {
      final doc = await transport.get(path);
      final value = doc?.value;
      if (doc == null || value is! Map) return;
      await transport.delete(path, ifRev: doc.rev);
      final at = DateTime.fromMillisecondsSinceEpoch((value['at'] as num? ?? 0).toInt(), isUtc: true);
      if (value['type'] != 'stop' || _now().toUtc().difference(at) > _commandLife) return;
      appLogger.i('Virtual channels: another TV took the channel over; closing the player here');
      _stop?.call();
    } on HubUnavailable {
      _hub.markUnreachable();
    }
  }
}
