import '../services/settings_service.dart';
import '../utils/platform_detector.dart';
import 'active_profile_provider.dart';

enum AppOpening { coldLaunch, resume }

const whoIsWatchingTimeout = Duration(hours: 1);

final DateTime _coldLaunchedAt = DateTime.now();

bool asksWhoIsWatching({
  required AppOpening opening,
  required bool askOnOpen,
  required int profileCount,
  required DateTime? lastPickedAt,
  required DateTime launchedAt,
}) =>
    opening == AppOpening.coldLaunch &&
    askOnOpen &&
    profileCount > 1 &&
    (lastPickedAt == null || launchedAt.difference(lastPickedAt) > whoIsWatchingTimeout);

extension ProfileSelectionPolicy on ActiveProfileProvider {
  /// The "ask for a profile every time the app opens" rule: the pref only bites
  /// when there is more than one profile to pick from.
  ///
  /// Stated once because the sites must agree — ActiveProfileBinder defers its
  /// cold-start bind exactly when this holds, and SetupScreen/MainScreen pop the
  /// picker exactly when it holds. If they drifted, the binder would defer a bind
  /// that nothing ever prompts for and the user would land on an unbound screen.
  bool requiresSelectionOnOpen(SettingsService settings, {AppOpening opening = AppOpening.coldLaunch}) {
    final askOnOpen = settings.read(SettingsService.requireProfileSelectionOnOpen);
    if (!PlatformDetector.isAppleTV()) return askOnOpen && hasMultipleProfiles;
    return asksWhoIsWatching(
      opening: opening,
      askOnOpen: askOnOpen,
      profileCount: profiles.length,
      lastPickedAt: active?.lastUsedAt,
      launchedAt: _coldLaunchedAt,
    );
  }
}
