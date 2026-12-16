/// Setting a reminder for a later program, and the countdown that switches
/// channel when one is due.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_button.dart';
import '../../i18n/strings.g.dart';
import '../../media/media_item.dart';
import '../../utils/dialogs.dart';
import '../../utils/snackbar_helper.dart';
import '../channel_launcher.dart';
import '../program_title.dart';
import '../reminders.dart';
import '../virtual_channel.dart';
import '../virtual_channels_provider.dart';
import 'ztv_style.dart';

/// A later program was chosen: offer to set (or cancel) a reminder that
/// switches to [channel] when [item] starts at [start].
Future<void> offerReminder(
  BuildContext context,
  VirtualChannel channel, {
  required MediaItem item,
  required DateTime start,
}) async {
  final vc = t.virtualChannels;
  final reminders = context.read<VirtualChannelsProvider>().reminders;
  await reminders.load();
  if (!context.mounted) return;
  final is24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
  final time = ztvClock(start, is24Hour: is24Hour);
  final where = '${channel.number} ${channel.name}';
  final title = programTitle(item);
  final set = reminders.has(channel.id, start);
  final choice = await showOptionPickerDialog<bool>(
    context,
    title: vc.reminderAbout(title: title, time: time, channel: where),
    options: [
      if (set)
        (icon: Symbols.notifications_off_rounded, label: vc.reminderCancel, value: false)
      else
        (icon: Symbols.notifications_active_rounded, label: vc.reminderSet(time: time), value: true),
    ],
  );
  if (choice == null || !context.mounted) return;
  await setReminder(context, channel, item: item, start: start, on: choice);
}

/// Set ([on]) or cancel the reminder for [item] at [start] on [channel], and
/// say so.
Future<void> setReminder(
  BuildContext context,
  VirtualChannel channel, {
  required MediaItem item,
  required DateTime start,
  required bool on,
}) async {
  final vc = t.virtualChannels;
  final reminders = context.read<VirtualChannelsProvider>().reminders;
  final time = ztvClock(start, is24Hour: MediaQuery.alwaysUse24HourFormatOf(context));
  final where = '${channel.number} ${channel.name}';
  if (on) {
    await reminders.add(
      ChannelReminder(
        channelId: channel.id,
        channelNumber: channel.number,
        channelName: channel.name,
        title: programTitle(item),
        start: start,
      ),
    );
    if (context.mounted) showSuccessSnackBar(context, vc.reminderSetDone(channel: where, time: time));
  } else {
    await reminders.remove(channel.id, start);
    if (context.mounted) showAppSnackBar(context, vc.reminderCancelled);
  }
}

/// A reminder is due: count down to the start, then switch to its channel,
/// unless the viewer stays where they are. [navigator] is the app's root
/// navigator, so this works from any screen.
Future<void> showReminderDue(NavigatorState navigator, ChannelReminder reminder) async {
  final context = navigator.overlay?.context ?? navigator.context;
  final provider = context.read<VirtualChannelsProvider>();
  // Already on that channel: nothing to do.
  if (provider.watchingChannelId == reminder.channelId) return;
  final channel = provider.channelById(reminder.channelId);
  if (channel == null) return;
  final watch = await showDialog<bool>(
    context: context,
    builder: (_) => _ReminderDueDialog(reminder: reminder),
  );
  if (watch != true || !navigator.mounted) return;
  // Leave whatever is open (a player included) and tune in.
  navigator.popUntil((route) => route.isFirst);
  final tuneContext = navigator.overlay?.context ?? navigator.context;
  if (!tuneContext.mounted) return;
  final tuned = await tuneToChannel(tuneContext, channel);
  if (!tuned && tuneContext.mounted) {
    showErrorSnackBar(tuneContext, t.virtualChannels.nothingOnNow(channel: channel.name));
  }
}

class _ReminderDueDialog extends StatefulWidget {
  const _ReminderDueDialog({required this.reminder});

  final ChannelReminder reminder;

  @override
  State<_ReminderDueDialog> createState() => _ReminderDueDialogState();
}

class _ReminderDueDialogState extends State<_ReminderDueDialog> {
  /// At least this long to read it, when the reminder fires late.
  static const _shortest = Duration(seconds: 8);

  late final DateTime _switchAt;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final start = widget.reminder.start;
    _switchAt = start.difference(now) < _shortest ? now.add(_shortest) : start;
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      if (!DateTime.now().isBefore(_switchAt)) {
        _tick?.cancel();
        Navigator.of(context).pop(true);
      } else {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vc = t.virtualChannels;
    final r = widget.reminder;
    final left = _switchAt.difference(DateTime.now());
    final seconds = (left.inMilliseconds / 1000).ceil().clamp(0, 999);
    return Dialog(
      backgroundColor: Colors.transparent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ZtvBox(
          tone: ZtvTone.channel,
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: .min,
            crossAxisAlignment: .stretch,
            children: [
              Row(
                children: [
                  const Icon(Symbols.notifications_active_rounded, size: 22),
                  const SizedBox(width: 10),
                  Text(
                    vc.reminderDueHeading(channel: '${r.channelNumber} ${r.channelName.toUpperCase()}'),
                    style: Ztv.text(17, weight: FontWeight.w700, letterSpacing: 1),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                r.title,
                maxLines: 2,
                overflow: .ellipsis,
                style: Ztv.text(26, weight: FontWeight.w800, color: Ztv.yellow, shadows: Ztv.dropShadow),
              ),
              const SizedBox(height: 6),
              Text(vc.reminderSwitchingIn(n: seconds), style: Ztv.text(18, weight: FontWeight.w600, color: Ztv.sky)),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: .end,
                children: [
                  FocusableButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: Text(vc.reminderStay),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FocusableButton(
                    autofocus: true,
                    onPressed: () => Navigator.of(context).pop(true),
                    child: FilledButton(
                      onPressed: () => Navigator.of(context).pop(true),
                      child: Text(vc.reminderWatchNow),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
