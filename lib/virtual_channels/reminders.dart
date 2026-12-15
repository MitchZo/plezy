/// Reminders for programs later on a channel: shortly before one starts,
/// with the TV on and the app in front, the app offers to switch to its
/// channel and does so when it starts, like a cable box's reminder.
///
/// Kept on this TV (each TV's reminders switch that TV).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/app_logger.dart';

class ChannelReminder {
  const ChannelReminder({
    required this.channelId,
    required this.channelNumber,
    required this.channelName,
    required this.title,
    required this.start,
  });

  final String channelId;
  final int channelNumber;
  final String channelName;

  /// The program, as the guide names it.
  final String title;
  final DateTime start;

  bool isFor(String channelId, DateTime start) =>
      channelId == this.channelId && start.isAtSameMomentAs(this.start);

  Map<String, Object?> toJson() => {
    'channelId': channelId,
    'channelNumber': channelNumber,
    'channelName': channelName,
    'title': title,
    'start': start.toUtc().millisecondsSinceEpoch,
  };

  static ChannelReminder? fromJson(Object? json) {
    if (json is! Map) return null;
    try {
      return ChannelReminder(
        channelId: json['channelId'] as String,
        channelNumber: (json['channelNumber'] as num).toInt(),
        channelName: json['channelName'] as String,
        title: json['title'] as String,
        start: DateTime.fromMillisecondsSinceEpoch((json['start'] as num).toInt(), isUtc: true).toLocal(),
      );
    } catch (_) {
      return null;
    }
  }
}

class ChannelReminders extends ChangeNotifier with WidgetsBindingObserver {
  ChannelReminders({Future<SharedPreferences> Function()? prefs, DateTime Function()? now, bool observeApp = true})
    : _prefs = prefs ?? SharedPreferences.getInstance,
      _now = now ?? DateTime.now,
      _observeApp = observeApp {
    if (observeApp) WidgetsBinding.instance.addObserver(this);
  }

  final Future<SharedPreferences> Function() _prefs;
  final DateTime Function() _now;
  final bool _observeApp;

  static const _key = 'virtual_channels.v1.reminders';

  /// How long before the start the offer to switch appears.
  static const lead = Duration(seconds: 15);

  /// How long after the start a reminder still fires (the app came back to
  /// the front, or the timer ran late). After that it is dropped as missed.
  static const grace = Duration(minutes: 2);

  final List<ChannelReminder> _reminders = [];
  Timer? _timer;
  Future<void>? _loading;

  /// Called when a reminder is due, with the TV on and the app in front.
  void Function(ChannelReminder reminder)? onDue;

  List<ChannelReminder> get upcoming => List.unmodifiable(_reminders);

  bool has(String channelId, DateTime start) => _reminders.any((r) => r.isFor(channelId, start));

  /// Read the saved reminders (once; later calls wait for the same read).
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final raw = (await _prefs()).getString(_key);
    if (raw != null) {
      try {
        _reminders.addAll([
          for (final entry in jsonDecode(raw) as List)
            ?ChannelReminder.fromJson(entry),
        ]);
      } catch (e, st) {
        appLogger.w('Virtual channels: reminders are unreadable', error: e, stackTrace: st);
      }
    }
    _dropMissed();
    _arm();
    notifyListeners();
  }

  Future<void> add(ChannelReminder reminder) async {
    await load();
    _reminders
      ..removeWhere((r) => r.isFor(reminder.channelId, reminder.start))
      ..add(reminder)
      ..sort((a, b) => a.start.compareTo(b.start));
    await _save();
    _arm();
    notifyListeners();
  }

  Future<void> remove(String channelId, DateTime start) async {
    await load();
    _reminders.removeWhere((r) => r.isFor(channelId, start));
    await _save();
    _arm();
    notifyListeners();
  }

  Future<void> _save() async {
    await (await _prefs()).setString(_key, jsonEncode([for (final r in _reminders) r.toJson()]));
  }

  void _dropMissed() {
    final cutoff = _now().subtract(grace);
    _reminders.removeWhere((r) => r.start.isBefore(cutoff));
  }

  /// Set the timer for the next reminder.
  void _arm() {
    _timer?.cancel();
    _timer = null;
    if (_reminders.isEmpty) return;
    final next = _reminders.first;
    final wait = next.start.subtract(lead).difference(_now());
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _fire);
  }

  void _fire() {
    _dropMissed();
    final now = _now();
    final due = [
      for (final r in _reminders)
        if (!r.start.subtract(lead).isAfter(now)) r,
    ];
    if (due.isEmpty) {
      _arm();
      return;
    }
    _reminders.removeWhere(due.contains);
    unawaited(_save());
    notifyListeners();
    // Only with the app in front: a TV that is off or showing something
    // else is left alone, and the reminder counts as missed.
    final active = !_observeApp || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (active) {
      // Two at once: the later-starting one wins, as the last to switch.
      final reminder = due.last;
      appLogger.i('Virtual channels: reminder for ${reminder.title} on ${reminder.channelNumber}');
      onDue?.call(reminder);
    }
    _arm();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Timers do not run while the app is away; catch up when it returns.
    if (state == AppLifecycleState.resumed) _fire();
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_observeApp) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
