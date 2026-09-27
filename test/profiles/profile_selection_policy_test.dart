import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/connection/connection.dart';
import 'package:plezy/connection/connection_registry.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/models/plex/plex_home_user.dart';
import 'package:plezy/profiles/active_profile_provider.dart';
import 'package:plezy/profiles/plex_home_service.dart';
import 'package:plezy/profiles/profile.dart';
import 'package:plezy/profiles/profile_connection_registry.dart';
import 'package:plezy/profiles/profile_registry.dart';
import 'package:plezy/profiles/profile_selection_policy.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/services/storage_service.dart';
import 'package:plezy/utils/platform_detector.dart';

import '../test_helpers/prefs.dart';

final _launch = DateTime(2026, 9, 27, 8);

bool _asks({
  AppOpening opening = AppOpening.coldLaunch,
  bool askOnOpen = true,
  int profileCount = 2,
  required DateTime? lastPickedAt,
}) => asksWhoIsWatching(
  opening: opening,
  askOnOpen: askOnOpen,
  profileCount: profileCount,
  lastPickedAt: lastPickedAt,
  launchedAt: _launch,
);

PlexHomeUser _homeUser(String uuid, String name) => PlexHomeUser(
  id: 1,
  uuid: uuid,
  title: name,
  thumb: '',
  hasPassword: false,
  restricted: false,
  updatedAt: null,
  admin: false,
  guest: false,
  protected: false,
);

void main() {
  group('asksWhoIsWatching', () {
    test('a cold launch with a stale pick asks', () {
      expect(_asks(lastPickedAt: _launch.subtract(const Duration(hours: 1, minutes: 1))), isTrue);
    });

    test('a cold launch with a pick under an hour old skips', () {
      expect(_asks(lastPickedAt: _launch.subtract(const Duration(minutes: 59))), isFalse);
    });

    test('a cold launch with no recorded pick asks', () {
      expect(_asks(lastPickedAt: null), isTrue);
    });

    test('a single user skips even with a stale pick', () {
      expect(_asks(profileCount: 1, lastPickedAt: _launch.subtract(const Duration(days: 1))), isFalse);
    });

    test('the setting off skips even with a stale pick', () {
      expect(_asks(askOnOpen: false, lastPickedAt: _launch.subtract(const Duration(days: 1))), isFalse);
    });

    test('a resume from background never asks', () {
      expect(_asks(opening: AppOpening.resume, lastPickedAt: _launch.subtract(const Duration(days: 1))), isFalse);
      expect(_asks(opening: AppOpening.resume, lastPickedAt: null), isFalse);
    });
  });

  group('requiresSelectionOnOpen', () {
    late AppDatabase db;
    late PlexHomeService plexHome;
    late ActiveProfileProvider provider;
    late StorageService storage;
    late SettingsService settings;
    late String activeId;

    setUp(() async {
      resetSharedPreferencesForTest();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      final connections = ConnectionRegistry(db);
      final profileConnections = ProfileConnectionRegistry(db);
      storage = await StorageService.getInstance();
      settings = await SettingsService.getInstance();
      final account = PlexAccountConnection(
        id: 'plex-account',
        accountToken: 'token',
        clientIdentifier: 'client',
        accountLabel: 'Plex',
        createdAt: DateTime(2026, 1, 1),
      );
      final users = [_homeUser('aaaaaaaaaaaaaaaa', 'Parent'), _homeUser('bbbbbbbbbbbbbbbb', 'Kid')];
      await connections.upsert(account);
      await storage.savePlexHomeUsersCache(account.id, [for (final u in users) u.toJson()]);
      activeId = plexHomeProfileId(accountConnectionId: account.id, homeUserUuid: users.first.uuid);
      await storage.setActiveProfileId(activeId);
      plexHome = PlexHomeService(
        connections: connections,
        profileConnections: profileConnections,
        storage: storage,
        plexHomeUserFetcher: (_) async => users,
      );
      provider = ActiveProfileProvider(
        registry: ProfileRegistry(db),
        plexHome: plexHome,
        connections: connections,
        profileConnections: profileConnections,
        storage: storage,
      );
    });

    tearDown(() async {
      TvDetectionService.debugSetAppleTVOverride(null);
      await provider.resetForTesting();
      provider.dispose();
      await plexHome.dispose();
      await db.close();
    });

    Future<void> pickedAgo(Duration age) async {
      await storage.markProfileUsed(activeId, DateTime.now().subtract(age));
      await provider.initialize();
      expect(provider.activeId, activeId);
      expect(provider.profiles, hasLength(2));
    }

    test('the ask-on-open setting defaults on for Apple TV only', () {
      TvDetectionService.debugSetAppleTVOverride(false);
      expect(settings.read(SettingsService.requireProfileSelectionOnOpen), isFalse);

      TvDetectionService.debugSetAppleTVOverride(true);
      expect(settings.read(SettingsService.requireProfileSelectionOnOpen), isTrue);
    });

    test('on Apple TV a stale pick asks by default', () async {
      TvDetectionService.debugSetAppleTVOverride(true);
      await pickedAgo(const Duration(hours: 3));

      expect(provider.requiresSelectionOnOpen(settings), isTrue);
    });

    test('on Apple TV a fresh pick skips', () async {
      TvDetectionService.debugSetAppleTVOverride(true);
      await settings.write(SettingsService.requireProfileSelectionOnOpen, true);
      await pickedAgo(const Duration(minutes: 10));

      expect(provider.requiresSelectionOnOpen(settings), isFalse);
    });

    test('on Apple TV a resume never asks', () async {
      TvDetectionService.debugSetAppleTVOverride(true);
      await settings.write(SettingsService.requireProfileSelectionOnOpen, true);
      await pickedAgo(const Duration(hours: 3));

      expect(provider.requiresSelectionOnOpen(settings, opening: AppOpening.resume), isFalse);
    });

    test('on Apple TV the setting off skips', () async {
      TvDetectionService.debugSetAppleTVOverride(true);
      await settings.write(SettingsService.requireProfileSelectionOnOpen, false);
      await pickedAgo(const Duration(hours: 3));

      expect(provider.requiresSelectionOnOpen(settings), isFalse);
    });

    test('elsewhere the setting asks on every open regardless of pick age', () async {
      TvDetectionService.debugSetAppleTVOverride(false);
      await settings.write(SettingsService.requireProfileSelectionOnOpen, true);
      await pickedAgo(const Duration(minutes: 10));

      expect(provider.requiresSelectionOnOpen(settings), isTrue);
      expect(provider.requiresSelectionOnOpen(settings, opening: AppOpening.resume), isTrue);
    });
  });
}
