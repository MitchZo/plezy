import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/plex/plex_home_user.dart';
import 'package:plezy/models/plex/plex_restriction.dart';
import 'package:plezy/profiles/plex_home_cache_codec.dart';

void main() {
  final user = PlexHomeUser(
    id: 1,
    uuid: 'user-1',
    title: 'Owner',
    thumb: '',
    hasPassword: false,
    restricted: false,
    updatedAt: null,
    admin: true,
    guest: false,
    protected: false,
  );

  test('round-trips the persisted Plex Home users format', () {
    final decoded = decodePlexHomeUsersCache(encodePlexHomeUsersCacheJson([user]));

    expect(decoded.map((entry) => entry.toJson()), [user.toJson()]);
  });

  test('rejects cache payloads that are not lists', () {
    expect(() => decodePlexHomeUsersCache('{"uuid":"user-1"}'), throwsFormatException);
  });

  test('ignores non-object entries for compatibility with existing caches', () {
    final decoded = decodePlexHomeUsersCache('[null, 1, "bad", ${encodePlexHomeUsersCacheJson([user]).substring(1)}');

    expect(decoded.map((entry) => entry.toJson()), [user.toJson()]);
  });

  group('restriction level', () {
    PlexHomeUser restrictedUser(PlexRestrictionProfile? profile) => PlexHomeUser(
      id: 2,
      uuid: 'user-2',
      title: 'Kid',
      thumb: '',
      hasPassword: false,
      restricted: true,
      updatedAt: null,
      admin: false,
      guest: false,
      protected: false,
      restrictionProfile: profile,
    );

    for (final (profile, level) in [
      (PlexRestrictionProfile.littleKid, PlexRestrictionLevel.youngerKid),
      (PlexRestrictionProfile.olderKid, PlexRestrictionLevel.olderKid),
      (PlexRestrictionProfile.teen, PlexRestrictionLevel.teen),
    ]) {
      test('$profile survives the cache round trip as $level', () {
        final decoded = decodePlexHomeUsersCache(encodePlexHomeUsersCacheJson([restrictedUser(profile), user]));

        expect(decoded.first.restrictionProfile, profile);
        expect(decoded.first.restrictionLevel, level);
        expect(decoded.last.restrictionLevel, PlexRestrictionLevel.none);
      });
    }

    test('a restricted user without a profile is still older kid after the round trip', () {
      final decoded = decodePlexHomeUsersCache(encodePlexHomeUsersCacheJson([restrictedUser(null)]));

      expect(decoded.single.restrictionLevel, PlexRestrictionLevel.olderKid);
      expect(decoded.single.lacksRestrictionProfile, isTrue);
    });
  });
}
