import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/connection/connection.dart';
import 'package:plezy/connection/connection_registry.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/database/tvos_database_recovery_store.dart';
import 'package:plezy/profiles/profile.dart';
import 'package:plezy/profiles/profile_connection.dart';
import 'package:plezy/profiles/profile_connection_registry.dart';
import 'package:plezy/profiles/profile_registry.dart';
import 'package:plezy/services/base_shared_preferences_service.dart';
import 'package:plezy/services/credential_vault.dart';
import 'package:plezy/services/keychain_store.dart';
import 'package:plezy/services/plex_auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/prefs.dart';

final class _FakeKeychain implements KeychainStore {
  final Map<String, String> items = {};

  @override
  Future<String?> read(String account) async => items[account];

  @override
  Future<void> write(String account, String value) async => items[account] = value;

  @override
  Future<void> delete(String account) async => items.remove(account);
}

const _plexAccountToken = 'plex-account-token-canary';
const _plexServerToken = 'plex-server-token-canary';
const _jellyfinToken = 'jellyfin-token-canary';
const _embyToken = 'emby-token-canary';
const _homeUserToken = 'home-user-token-canary';
const _tokens = [_plexAccountToken, _plexServerToken, _jellyfinToken, _embyToken, _homeUserToken];

void _expectNoToken(String stored) {
  for (final token in _tokens) {
    expect(stored, isNot(contains(token)));
  }
  expect(stored, isNot(contains('enc:v1:')));
}

PlexAccountConnection _plex() => PlexAccountConnection(
  id: 'plex-1',
  accountToken: _plexAccountToken,
  clientIdentifier: 'cid-plex-1',
  accountLabel: 'admin',
  servers: [
    PlexServer(
      name: 'Living Room Server',
      clientIdentifier: 'server-1',
      accessToken: _plexServerToken,
      connections: [
        PlexConnection(
          protocol: 'https',
          address: 'plex.invalid',
          port: 443,
          uri: 'https://plex.invalid',
          local: false,
          relay: false,
          ipv6: false,
        ),
      ],
      owned: true,
    ),
  ],
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

JellyfinConnection _jellyfin() => JellyfinConnection(
  id: 'jellyfin-1',
  baseUrl: 'https://jellyfin.invalid',
  serverName: 'Jellyfin',
  serverMachineId: 'jellyfin-machine',
  userId: 'jellyfin-user',
  userName: 'Jellyfin User',
  accessToken: _jellyfinToken,
  deviceId: 'device-1',
  createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
);

Future<void> _seedSignedIn(AppDatabase db) async {
  await ConnectionRegistry(db).upsert(_plex());
  await ConnectionRegistry(db).upsert(_jellyfin());
  await ProfileRegistry(
    db,
  ).upsert(Profile.local(id: 'home-user', displayName: 'Kid', createdAt: DateTime.fromMillisecondsSinceEpoch(2000)));
  await ProfileConnectionRegistry(db).upsert(
    const ProfileConnection(
      profileId: 'home-user',
      connectionId: 'plex-1',
      userToken: _homeUserToken,
      userIdentifier: 'home-user-uuid',
    ),
  );
}

Future<void> _expectSignedIn(AppDatabase db) async {
  CredentialVault.invalidateCache();
  final plex = await ConnectionRegistry(db).getPlexAccount('plex-1');
  expect(plex?.accountToken, _plexAccountToken);
  expect(plex?.servers.single.accessToken, _plexServerToken);
  final jellyfin = await ConnectionRegistry(db).get('jellyfin-1');
  expect((jellyfin as JellyfinConnection?)?.accessToken, _jellyfinToken);
  final homeUser = await ProfileConnectionRegistry(db).get('home-user', 'plex-1');
  expect(homeUser?.userToken, _homeUserToken);
}

Future<String> _databaseTokenColumns(AppDatabase db) async => jsonEncode([
  for (final row in await db.select(db.connections).get()) row.configJson,
  for (final row in await db.select(db.profileConnections).get()) row.userToken,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeKeychain keychain;

  setUp(() {
    resetSharedPreferencesForTest();
    keychain = _FakeKeychain();
    CredentialVault.keychainForTesting = keychain;
  });

  tearDown(() => CredentialVault.keychainForTesting = null);

  group('Keychain-backed CredentialVault', () {
    test('every token kind round-trips through the Keychain as a reference', () async {
      final plex = await CredentialVault.protectConnectionConfig('plex', {
        'accountToken': _plexAccountToken,
        'servers': [
          {'accessToken': _plexServerToken},
        ],
      });
      final jellyfin = await CredentialVault.protectConnectionConfig('jellyfin', {'accessToken': _jellyfinToken});
      final emby = await CredentialVault.protectConnectionConfig('emby', {'accessToken': _embyToken});
      final homeUser = await CredentialVault.protect(_homeUserToken);

      _expectNoToken(jsonEncode([plex, jellyfin, emby, homeUser]));
      expect(CredentialVault.isProtected(homeUser), isTrue);
      expect(keychain.items.values, containsAll(_tokens));

      CredentialVault.invalidateCache();
      final revealedPlex = await CredentialVault.revealConnectionConfig('plex', plex);
      expect(revealedPlex.config['accountToken'], _plexAccountToken);
      expect((revealedPlex.config['servers'] as List).single['accessToken'], _plexServerToken);
      expect(revealedPlex.migrated, isFalse);
      expect((await CredentialVault.revealConnectionConfig('jellyfin', jellyfin)).config['accessToken'], _jellyfinToken);
      expect((await CredentialVault.revealConnectionConfig('emby', emby)).config['accessToken'], _embyToken);
      expect(await CredentialVault.reveal(homeUser), _homeUserToken);
    });

    test('a vault-encrypted token migrates to a Keychain reference', () async {
      CredentialVault.keychainForTesting = null;
      final legacy = await CredentialVault.protect(_homeUserToken);
      final legacyConfig = await CredentialVault.protectConnectionConfig('plex', {
        'accountToken': _plexAccountToken,
        'servers': const [],
      });
      CredentialVault.keychainForTesting = keychain;

      expect(CredentialVault.isProtected(legacy), isFalse);
      final migrated = await CredentialVault.protect(legacy);
      _expectNoToken(migrated);
      expect(CredentialVault.isProtected(migrated), isTrue);
      CredentialVault.invalidateCache();
      expect(await CredentialVault.reveal(migrated), _homeUserToken);

      final revealed = await CredentialVault.revealConnectionConfig('plex', legacyConfig);
      expect(revealed.config['accountToken'], _plexAccountToken);
      expect(revealed.migrated, isTrue);
    });

    test('protecting a token already in the Keychain reuses its item', () async {
      final reference = await CredentialVault.protect(_homeUserToken);
      CredentialVault.invalidateCache();
      expect(await CredentialVault.reveal(reference), _homeUserToken);

      expect(await CredentialVault.protect(_homeUserToken), reference);
      final concurrent = await Future.wait([CredentialVault.protect('other'), CredentialVault.protect('other')]);
      expect(concurrent.toSet(), hasLength(1));
      expect(keychain.items, hasLength(2));
    });

    test('a reference whose Keychain item is gone reads as a lost credential', () async {
      final reference = await CredentialVault.protect(_homeUserToken);
      keychain.items.clear();
      CredentialVault.invalidateCache();

      expect(await CredentialVault.reveal(reference), isNull);
    });

    test('an undecryptable vault-encrypted token is left in place for a later retry', () async {
      const unreadable = 'enc:v1:not-json';

      expect(await CredentialVault.protect(unreadable), unreadable);
      expect(keychain.items, isEmpty);
    });
  });

  group('Keychain-backed tvOS database', () {
    late Directory tempDir;
    late File databaseFile;
    late SharedPreferencesWithCache prefs;
    AppDatabase? database;

    Future<AppDatabaseBootstrap> open({KeychainStore? storeKeychain, TvosDatabaseRecoveryDebugCrash? crash}) async {
      final result = await AppDatabase.open(
        isTvos: true,
        databaseFile: databaseFile,
        preferences: prefs,
        recoveryStore: TvosDatabaseRecoveryStore(prefs, isTvos: true, keychain: storeKeychain, debugCrash: crash),
      );
      database = result.database;
      return result;
    }

    Future<void> deleteAndReinstall() async {
      await database?.close();
      database = null;
      for (final path in [databaseFile.path, '${databaseFile.path}-wal', '${databaseFile.path}-shm']) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      resetSharedPreferencesForTest();
      prefs = await BaseSharedPreferencesService.sharedCache();
      CredentialVault.keychainForTesting = keychain;
    }

    String recoveryImages() => jsonEncode([
      prefs.getString(TvosDatabaseRecoveryStore.identityKey),
      keychain.items[TvosDatabaseRecoveryStore.keychainIdentityAccount],
    ]);

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('plezy_keychain_tokens_');
      databaseFile = File('${tempDir.path}/plezy_downloads.db');
      prefs = await BaseSharedPreferencesService.sharedCache();
    });

    tearDown(() async {
      await database?.close();
      database = null;
      await tempDir.delete(recursive: true);
    });

    test('an upgraded install moves database-held tokens into the Keychain and keeps its sign-in', () async {
      CredentialVault.keychainForTesting = null;
      final legacy = await open();
      await _seedSignedIn(legacy.database);
      expect(await _databaseTokenColumns(legacy.database), contains('enc:v1:'));
      await legacy.database.close();

      CredentialVault.keychainForTesting = keychain;
      final upgraded = await open(storeKeychain: keychain);
      expect(upgraded.recoveryOutcome, TvosDatabaseRecoveryOutcome.adoptedExistingDatabase);
      _expectNoToken(await _databaseTokenColumns(upgraded.database));
      _expectNoToken(recoveryImages());
      expect(keychain.items[TvosDatabaseRecoveryStore.keychainIdentityAccount], isNotNull);
      await _expectSignedIn(upgraded.database);

      await deleteAndReinstall();
      final reinstalled = await open(storeKeychain: keychain);
      expect(reinstalled.recoveryOutcome, TvosDatabaseRecoveryOutcome.restored);
      await _expectSignedIn(reinstalled.database);
    });

    test('a delete and reinstall restores every token from the Keychain', () async {
      final first = await open(storeKeychain: keychain);
      expect(first.recoveryOutcome, TvosDatabaseRecoveryOutcome.fresh);
      await _seedSignedIn(first.database);
      _expectNoToken(await _databaseTokenColumns(first.database));
      _expectNoToken(recoveryImages());

      await deleteAndReinstall();
      final reinstalled = await open(storeKeychain: keychain);
      expect(reinstalled.recoveryOutcome, TvosDatabaseRecoveryOutcome.restored);
      _expectNoToken(await _databaseTokenColumns(reinstalled.database));
      _expectNoToken(recoveryImages());
      await _expectSignedIn(reinstalled.database);
    });

    test('an identity mutation interrupted after its database commit leaves no stale image to restore', () async {
      var crashAfterCommit = false;
      final first = await open(
        storeKeychain: keychain,
        crash: (point) async {
          if (crashAfterCommit && point == TvosDatabaseRecoveryCrashPoint.afterDatabaseMutation) {
            throw StateError('injected crash');
          }
        },
      );
      await _seedSignedIn(first.database);

      crashAfterCommit = true;
      await expectLater(ConnectionRegistry(first.database).remove('jellyfin-1'), throwsStateError);

      await deleteAndReinstall();
      final reinstalled = await open(storeKeychain: keychain);
      expect(reinstalled.recoveryOutcome, TvosDatabaseRecoveryOutcome.fresh);
    });

    test('an undecryptable vault-encrypted Home user token is cleared instead of crashing', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await _seedSignedIn(db);
      await db
          .update(db.profileConnections)
          .write(const ProfileConnectionsCompanion(userToken: Value('enc:v1:not-json')));

      final homeUser = await ProfileConnectionRegistry(db).get('home-user', 'plex-1');
      expect(homeUser?.userToken, isNull);
      expect((await db.select(db.profileConnections).getSingle()).userToken, isEmpty);
    });
  });
}
