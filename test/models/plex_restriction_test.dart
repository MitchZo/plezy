import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/plex/plex_home.dart';
import 'package:plezy/models/plex/plex_home_user.dart';
import 'package:plezy/models/plex/plex_restriction.dart';

Map<String, dynamic> _homeUserJson({required bool restricted, Object? restrictionProfile, bool omitProfile = false}) =>
    {
      'id': 11,
      'uuid': 'aaaaaaaaaaaaaaaa',
      'title': 'Kid',
      'thumb': '',
      'hasPassword': false,
      'restricted': restricted,
      'admin': false,
      'guest': false,
      'protected': false,
      if (!omitProfile) 'restrictionProfile': restrictionProfile,
    };

void main() {
  group('home users listing restriction level', () {
    for (final (wire, level) in [
      ('little_kid', PlexRestrictionLevel.youngerKid),
      ('older_kid', PlexRestrictionLevel.olderKid),
      ('teen', PlexRestrictionLevel.teen),
    ]) {
      test('restricted user with restrictionProfile "$wire" is $level', () {
        final home = PlexHome.fromJson({
          'id': 1,
          'users': [_homeUserJson(restricted: true, restrictionProfile: wire)],
        });

        expect(home.users.single.restrictionLevel, level);
      });
    }

    test('restricted user without a restrictionProfile field is older kid', () {
      final user = PlexHomeUser.fromJson(_homeUserJson(restricted: true, omitProfile: true));

      expect(user.restrictionLevel, PlexRestrictionLevel.olderKid);
      expect(user.lacksRestrictionProfile, isTrue);
    });

    test('restricted user with a null restrictionProfile is older kid', () {
      final user = PlexHomeUser.fromJson(_homeUserJson(restricted: true, restrictionProfile: null));

      expect(user.restrictionLevel, PlexRestrictionLevel.olderKid);
    });

    test('restricted user with an unknown restrictionProfile is older kid', () {
      final user = PlexHomeUser.fromJson(_homeUserJson(restricted: true, restrictionProfile: 'adult'));

      expect(user.restrictionLevel, PlexRestrictionLevel.olderKid);
    });

    test('unrestricted user is none', () {
      final user = PlexHomeUser.fromJson(_homeUserJson(restricted: false, omitProfile: true));

      expect(user.restrictionLevel, PlexRestrictionLevel.none);
      expect(user.lacksRestrictionProfile, isFalse);
    });

    test('unrestricted user is none even when a restrictionProfile is present', () {
      final user = PlexHomeUser.fromJson(_homeUserJson(restricted: false, restrictionProfile: 'little_kid'));

      expect(user.restrictionLevel, PlexRestrictionLevel.none);
    });
  });

  group('restrictionProfileFromContentRatingFilters', () {
    for (final (filters, expected) in <(List<String>, PlexRestrictionProfile?)>[
      (['contentRating=G'], PlexRestrictionProfile.littleKid),
      (['', 'contentRating=TV-Y%2CTV-G'], PlexRestrictionProfile.littleKid),
      (['contentRating=G%2CPG'], PlexRestrictionProfile.olderKid),
      (['contentRating=G%2CPG', 'contentRating=TV-Y%2CTV-G%2CTV-Y7%2CTV-PG'], PlexRestrictionProfile.olderKid),
      (['contentRating=G%2CPG%2CPG-13'], PlexRestrictionProfile.teen),
      (['contentRating=G', 'contentRating=TV-14'], PlexRestrictionProfile.teen),
      (['contentRating=g%2C%20pg'], PlexRestrictionProfile.olderKid),
      (['contentRating=G%2CPG&label!=Adult'], PlexRestrictionProfile.olderKid),
      (['contentRating!=R%2CNC-17'], null),
      (['contentRating!=PG-13%2CR', 'contentRating!=TV-14%2CTV-MA'], null),
      (['contentRating=G&contentRating!=PG-13'], PlexRestrictionProfile.littleKid),
      (['label=Kids'], null),
      (['', ''], null),
      (<String>[], null),
    ]) {
      test('$filters derives $expected', () {
        expect(restrictionProfileFromContentRatingFilters(filters), expected);
      });
    }
  });

  group('restrictionProfilesFromUsersXml', () {
    test('maps each user id to the profile derived from its movie and TV filters', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<MediaContainer friendlyName="myPlex" identifier="com.plexapp.plugins.myplex" totalSize="3" size="3">
  <User id="11" title="Kid" restricted="1" home="1" filterAll="" filterMovies="contentRating=G%2CPG" filterMusic="" filterPhotos="" filterTelevision="contentRating=TV-Y%2CTV-G%2CTV-Y7%2CTV-PG">
    <Server id="1" name="Home" />
  </User>
  <User id="12" title="Teen" restricted="1" home="1" filterMovies="" filterTelevision="contentRating=TV-14" />
  <User id="13" title="Friend" restricted="0" home="0" filterMovies="" filterTelevision="" />
</MediaContainer>
''';

      expect(restrictionProfilesFromUsersXml(xml), {
        11: PlexRestrictionProfile.olderKid,
        12: PlexRestrictionProfile.teen,
      });
    });
  });
}
