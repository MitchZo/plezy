import 'dart:async';

import 'package:flutter/material.dart';

import '../i18n/strings.g.dart';
import '../screens/companion_remote/mobile_remote_screen.dart';
import '../screens/profile/profile_switch_screen.dart';
import '../screens/profile/profile_teardown.dart';
import '../utils/dialogs.dart';
import '../utils/platform_detector.dart';
import '../watch_together/watch_together.dart';
import '../widgets/companion_remote/remote_session_dialog.dart';

void openWatchTogether(BuildContext context) {
  unawaited(Navigator.push(context, MaterialPageRoute(builder: (_) => const WatchTogetherScreen())));
}

void openCompanionRemote(BuildContext context) {
  if (PlatformDetector.shouldActAsRemoteHost(context)) {
    unawaited(RemoteSessionDialog.show(context));
  } else {
    unawaited(Navigator.push(context, MaterialPageRoute(builder: (_) => const MobileRemoteScreen())));
  }
}

void openProfilePicker(BuildContext context) {
  unawaited(
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => const ProfileSwitchScreen())),
  );
}

Future<void> confirmAndLogOut(BuildContext context) async {
  final confirm = await showConfirmDialog(
    context,
    title: t.common.logout,
    message: t.messages.logoutConfirm,
    confirmText: t.common.logout,
    isDestructive: true,
  );
  if (confirm && context.mounted) await logoutAllProfiles(context);
}
