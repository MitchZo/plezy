import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/connection/connection.dart';
import 'package:plezy/models/plex/plex_home_user.dart';
import 'package:plezy/profiles/profile.dart';
import 'package:plezy/profiles/profile_connection.dart';
import 'package:plezy/profiles/profile_merge.dart';
import 'package:plezy/services/storage_service.dart';
import 'package:plezy/utils/platform_detector.dart';

import '../test_helpers/prefs.dart';

PlexHomeUser _homeUser(String uuid, String name) {
  return PlexHomeUser(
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
}

PlexAccountConnection _account(String id) {
  return PlexAccountConnection(
    id: id,
    accountToken: 'token-$id',
    clientIdentifier: 'client-$id',
    accountLabel: 'Plex',
    createdAt: DateTime(2026, 1, 1),
  );
}

void main() {
  setUp(() {
    resetSharedPreferencesForTest();
  });

  group('visibleProfileConnections', () {
    test('keeps all local profile connection rows', () {
      final profile = Profile.local(id: 'local-1', displayName: 'Owner', createdAt: DateTime(2026, 1, 1));
      const rows = [
        ProfileConnection(profileId: 'local-1', connectionId: 'plex-1', userIdentifier: 'u1'),
        ProfileConnection(profileId: 'local-1', connectionId: 'jellyfin-1', userIdentifier: 'u2'),
      ];

      expect(visibleProfileConnections(profile, rows), rows);
    });

    test('filters Plex Home parent token cache row', () {
      final profile = Profile.plexHome(
        id: 'plex-home-plex-1-user-1',
        displayName: 'Kid',
        parentConnectionId: 'plex-1',
        createdAt: DateTime(2026, 1, 1),
      );
      const rows = [
        ProfileConnection(profileId: 'plex-home-plex-1-user-1', connectionId: 'plex-1', userIdentifier: 'user-1'),
        ProfileConnection(profileId: 'plex-home-plex-1-user-1', connectionId: 'jellyfin-1', userIdentifier: 'user-2'),
      ];

      final visible = visibleProfileConnections(profile, rows);

      expect(visible, hasLength(1));
      expect(visible.single.connectionId, 'jellyfin-1');
    });
  });

  group('mergeLocalWithPlexHome', () {
    test('sorts local and Plex Home profiles by most recent usage', () async {
      final storage = await StorageService.getInstance();
      final plexProfileId = plexHomeProfileId(accountConnectionId: 'plex-1', homeUserUuid: 'home-1');
      await storage.markProfileUsed('local-older', DateTime(2026, 1, 2));
      await storage.markProfileUsed(plexProfileId, DateTime(2026, 1, 3));

      final profiles = mergeLocalWithPlexHome(
        locals: [
          Profile.local(id: 'local-older', displayName: 'Older', createdAt: DateTime(2026, 1, 1)),
          Profile.local(id: 'local-never', displayName: 'Never', createdAt: DateTime(2026, 1, 2)),
        ],
        plexHomeByConnectionId: {
          'plex-1': [_homeUser('home-1', 'Home')],
        },
        connectionsById: {'plex-1': _account('plex-1')},
        storage: storage,
      );

      expect(profiles.map((p) => p.id).toList(), [plexProfileId, 'local-older', 'local-never']);
      expect(profiles.first.lastUsedAt, DateTime(2026, 1, 3));
    });

    test('keeps never-used profiles in fallback order', () {
      final firstPlexId = plexHomeProfileId(accountConnectionId: 'plex-1', homeUserUuid: 'home-1');
      final secondPlexId = plexHomeProfileId(accountConnectionId: 'plex-1', homeUserUuid: 'home-2');

      final profiles = mergeLocalWithPlexHome(
        locals: [
          Profile.local(id: 'local-a', displayName: 'A', createdAt: DateTime(2026, 1, 1)),
          Profile.local(id: 'local-b', displayName: 'B', createdAt: DateTime(2026, 1, 2)),
        ],
        plexHomeByConnectionId: {
          'plex-1': [_homeUser('home-1', 'Home 1'), _homeUser('home-2', 'Home 2')],
        },
        connectionsById: {'plex-1': _account('plex-1')},
      );

      expect(profiles.map((p) => p.id).toList(), ['local-a', 'local-b', firstPlexId, secondPlexId]);
    });

    test('uses the newest local timestamp from storage or the database row', () async {
      final storage = await StorageService.getInstance();
      await storage.markProfileUsed('local-storage-newer', DateTime(2026, 1, 4));
      await storage.markProfileUsed('local-db-newer', DateTime(2026, 1, 2));

      final profiles = mergeLocalWithPlexHome(
        locals: [
          Profile.local(
            id: 'local-db-newer',
            displayName: 'DB newer',
            createdAt: DateTime(2026, 1, 1),
            lastUsedAt: DateTime(2026, 1, 3),
          ),
          Profile.local(id: 'local-storage-newer', displayName: 'Storage newer', createdAt: DateTime(2026, 1, 2)),
        ],
        plexHomeByConnectionId: const {},
        connectionsById: const {},
        storage: storage,
      );

      expect(profiles.map((p) => p.id).toList(), ['local-storage-newer', 'local-db-newer']);
      expect(profiles.first.lastUsedAt, DateTime(2026, 1, 4));
      expect(profiles.last.lastUsedAt, DateTime(2026, 1, 3));
    });

    test('keeps PIN-protected local profiles off Apple TV', () {
      final profiles = mergeLocalWithPlexHome(
        locals: [_pinnedLocal()],
        plexHomeByConnectionId: {
          'plex-1': [_homeUser('home-1', 'Home')],
        },
        connectionsById: {'plex-1': _account('plex-1')},
      );

      expect(profiles.map((p) => p.id), contains('local-kids'));
      expect(profiles.firstWhere((p) => p.id == 'local-kids').isPinProtected, isTrue);
    });
  });

  group('mergeLocalWithPlexHome on Apple TV', () {
    setUp(() => TvDetectionService.debugSetAppleTVOverride(true));
    tearDown(() => TvDetectionService.debugSetAppleTVOverride(null));

    test('lists only Plex Home users once a Plex account is connected', () {
      final profiles = mergeLocalWithPlexHome(
        locals: [
          _pinnedLocal(),
          Profile.local(id: 'local-owner', displayName: 'Owner', createdAt: DateTime(2026)),
        ],
        plexHomeByConnectionId: {
          'plex-1': [_homeUser('home-1', 'Parent'), _homeUser('home-2', 'Kid')],
        },
        connectionsById: {'plex-1': _account('plex-1'), 'jf-1': _jellyfin('jf-1')},
      );

      expect(profiles.map((p) => p.displayName), unorderedEquals(['Parent', 'Kid']));
      expect(profiles.every((p) => p.isPlexHome), isTrue);
    });

    test('keeps the implicit local profile of a Jellyfin-only install, without its PIN', () {
      final profiles = mergeLocalWithPlexHome(
        locals: [_pinnedLocal()],
        plexHomeByConnectionId: const {},
        connectionsById: {'jf-1': _jellyfin('jf-1')},
      );

      expect(profiles.map((p) => p.id), ['local-kids']);
      expect(profiles.single.isPinProtected, isFalse);
      expect(profiles.single.pinHash, isNull);
    });
  });
}

Profile _pinnedLocal() =>
    Profile.local(id: 'local-kids', displayName: 'Kids', pinHash: computePinHash('1234'), createdAt: DateTime(2026));

JellyfinConnection _jellyfin(String id) => JellyfinConnection(
  id: id,
  baseUrl: 'https://jellyfin.example',
  serverName: 'Jellyfin',
  serverMachineId: 'machine-$id',
  userId: 'user-$id',
  userName: 'User $id',
  accessToken: 'token-$id',
  deviceId: 'device-$id',
  createdAt: DateTime(2026),
);
