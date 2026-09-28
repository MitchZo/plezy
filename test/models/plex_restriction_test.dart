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
      (['contentRating=us%2FG%2Cus%2FPG-13'], PlexRestrictionProfile.teen),
      (['contentRating=TV%20Y'], PlexRestrictionProfile.littleKid),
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

  group('PlexRestrictionLevel.admits', () {
    const ladder = ['G', 'TV-Y', 'TV-G', 'PG', 'TV-Y7', 'TV-PG', 'PG-13', 'TV-14', 'R', 'TV-MA', 'NC-17'];
    for (final (level, allowed) in [
      (PlexRestrictionLevel.youngerKid, {'G', 'TV-Y', 'TV-G'}),
      (PlexRestrictionLevel.olderKid, {'G', 'TV-Y', 'TV-G', 'PG', 'TV-Y7', 'TV-PG'}),
      (PlexRestrictionLevel.teen, {'G', 'TV-Y', 'TV-G', 'PG', 'TV-Y7', 'TV-PG', 'PG-13', 'TV-14'}),
    ]) {
      test('$level admits exactly $allowed', () {
        expect(
          {for (final rating in ladder) rating: level.admits(rating)},
          {for (final rating in ladder) rating: allowed.contains(rating)},
        );
        expect(level.allowedRatings, allowed);
      });
    }

    for (final (raw, level, admitted) in [
      ('gb/PG', PlexRestrictionLevel.olderKid, true),
      ('gb/PG', PlexRestrictionLevel.youngerKid, false),
      ('us/PG-13', PlexRestrictionLevel.teen, true),
      ('us/PG-13', PlexRestrictionLevel.olderKid, false),
      ('TV-PG', PlexRestrictionLevel.olderKid, true),
      ('TV-PG', PlexRestrictionLevel.youngerKid, false),
      ('tv-pg', PlexRestrictionLevel.olderKid, true),
      ('TV PG', PlexRestrictionLevel.olderKid, true),
      (' TV-Y7 ', PlexRestrictionLevel.olderKid, true),
      ('pg13', PlexRestrictionLevel.teen, true),
      ('us/tv-g', PlexRestrictionLevel.youngerKid, true),
      ('gb/15', PlexRestrictionLevel.teen, false),
      ('NR', PlexRestrictionLevel.teen, false),
      ('Not Rated', PlexRestrictionLevel.teen, false),
    ]) {
      test('"$raw" at $level is ${admitted ? 'admitted' : 'refused'}', () {
        expect(level.admits(raw), admitted);
      });
    }

    for (final level in [PlexRestrictionLevel.youngerKid, PlexRestrictionLevel.olderKid, PlexRestrictionLevel.teen]) {
      test('$level refuses an unrated item', () {
        expect(level.admits(null), isFalse);
        expect(level.admits(''), isFalse);
        expect(level.admits('  '), isFalse);
      });
    }

    test('an adult profile carries no cap and admits everything, rated or not', () {
      expect(PlexRestrictionLevel.none.allowedRatings, isNull);
      for (final rating in [...ladder, 'gb/18', 'NR', '', null]) {
        expect(PlexRestrictionLevel.none.admits(rating), isTrue, reason: '$rating');
      }
    });

    test('Footloose (PG-13) is hidden below teen, Seinfeld (TV-PG) only at younger kid', () {
      expect(PlexRestrictionLevel.youngerKid.admits('PG-13'), isFalse);
      expect(PlexRestrictionLevel.olderKid.admits('PG-13'), isFalse);
      expect(PlexRestrictionLevel.teen.admits('PG-13'), isTrue);
      expect(PlexRestrictionLevel.youngerKid.admits('TV-PG'), isFalse);
      expect(PlexRestrictionLevel.olderKid.admits('TV-PG'), isTrue);
    });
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

  group('admitsTitle at the kid levels', () {
    const kids = [PlexRestrictionLevel.youngerKid, PlexRestrictionLevel.olderKid];

    test('a PG title released before 1984 is refused, one from 1984 on is admitted at older kid', () {
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG', year: 1975), isFalse, reason: 'Jaws');
      expect(
        PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG', year: 1954),
        isFalse,
        reason: 'Rear Window',
      );
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG', year: 1984), isTrue);
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG', year: 2015), isTrue);
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG'), isTrue, reason: 'no year, no rule');
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'G', year: 1964), isTrue, reason: 'Mary Poppins');
    });

    test('horror, thriller and drama are refused unless the title is also family, animation or children', () {
      for (final level in kids) {
        final rating = level == PlexRestrictionLevel.youngerKid ? 'G' : 'PG';
        expect(
          level.admitsTitle(contentRating: rating, year: 2000, genres: ['Thriller']),
          isFalse,
          reason: '$level',
        );
        expect(level.admitsTitle(contentRating: rating, year: 2000, genres: ['Comedy', 'Drama']), isFalse);
        expect(level.admitsTitle(contentRating: rating, year: 2000, genres: ['horror ']), isFalse);
        expect(
          level.admitsTitle(contentRating: rating, year: 2015, genres: ['Horror', 'Family']),
          isTrue,
          reason: 'Goosebumps',
        );
        expect(level.admitsTitle(contentRating: rating, year: 2000, genres: ['Drama', 'Animation']), isTrue);
        expect(level.admitsTitle(contentRating: rating, year: 2000, genres: ['Comedy']), isTrue);
      }
    });

    test('the extra rules do not touch teen or adult profiles, and never rescue a refused rating', () {
      expect(PlexRestrictionLevel.teen.admitsTitle(contentRating: 'PG', year: 1975, genres: ['Horror']), isTrue);
      expect(PlexRestrictionLevel.none.admitsTitle(contentRating: null, year: 1975, genres: ['Horror']), isTrue);
      expect(
        PlexRestrictionLevel.olderKid.admitsTitle(contentRating: 'PG-13', year: 2015, genres: ['Family']),
        isFalse,
      );
      expect(PlexRestrictionLevel.olderKid.admitsTitle(contentRating: null, year: 2015, genres: ['Family']), isFalse);
    });
  });
}
